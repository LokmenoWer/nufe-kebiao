import { useEffect, useState } from "react";
import { ArrowLeft, ChevronRight, UsersRound } from "lucide-react";
import { withQuery } from "../../api";
import { Modal } from "../../components/UI";
import * as T from "../../lib/time.js";
import { useApiResource } from "../../lib/useApiResource";
import { ResourceView } from "../academic/resource";
import { Classmates } from "./Classmates";
import type { ScheduleState } from "./useSchedule";

type Meeting = {
  date: string;
  original_date: string | null;
  start: string;
  end: string;
  teacher: string;
  room: string;
};
type Course = {
  lesson_id: number;
  name: string;
  code: string;
  student_count: number | null;
  course_type: string;
  credits: number | null;
  teachers: string[];
  unpublished: boolean;
  meetings: Meeting[];
};
type SemesterCalendar = {
  start: string;
  end: string;
  weeks: number;
  sunday_first: boolean;
  events: { name: string; start: string; end: string }[];
};
type Todos = { todos: { name: string; count: number }[] };
const fallback = "也可以在今日校园的「（新）本科生教务」中查看。";

function validCourses(data: { courses: Course[] }) {
  return (
    Array.isArray(data.courses) &&
    data.courses.every(
      (c) =>
        Number.isSafeInteger(c?.lesson_id) &&
        c.lesson_id > 0 &&
        typeof c.name === "string" &&
        Array.isArray(c.teachers) &&
        Array.isArray(c.meetings),
    )
  );
}
function validCalendar(data: SemesterCalendar) {
  return (
    !!T.parseISODate(data.start) &&
    !!T.parseISODate(data.end) &&
    Number.isInteger(data.weeks) &&
    data.weeks > 0 &&
    data.weeks <= 60 &&
    Array.isArray(data.events)
  );
}
function validTodos(data: Todos) {
  return Array.isArray(data.todos);
}

function CourseDetails({
  course,
  semesterId,
  goBack,
}: {
  course: Course;
  semesterId: number;
  goBack: () => void;
}) {
  const [roster, setRoster] = useState(false);
  return (
    <>
      <button className="button small secondary" onClick={goBack}>
        <ArrowLeft />
        全部课程
      </button>
      <h3>{course.name}</h3>
      <p className="form-hint">
        {[
          course.code,
          course.course_type,
          course.credits != null && `${course.credits} 学分`,
          course.teachers.join("、"),
          course.student_count != null && `${course.student_count} 人`,
        ]
          .filter(Boolean)
          .join(" · ")}
      </p>
      <div className="segmented" role="group" aria-label="课程信息">
        <button aria-pressed={!roster} className={roster ? "" : "active"} onClick={() => setRoster(false)}>
          上课安排
        </button>
        <button aria-pressed={roster} className={roster ? "active" : ""} onClick={() => setRoster(true)}>
          <UsersRound />
          同班同学
        </button>
      </div>
      {roster ? (
        <Classmates lessonId={course.lesson_id} semesterId={semesterId} />
      ) : course.meetings.length ? (
        <ol className="term-rows" aria-label="上课安排">
          {course.meetings.map((m, i) => (
            <li key={i}>
              <strong>
                {m.date}
                {m.original_date && <small>原定 {m.original_date}</small>}
              </strong>
              <span>
                {[m.start, m.end].filter(Boolean).join("–")}
                <small>{[m.room, m.teacher].filter(Boolean).join(" · ")}</small>
              </span>
            </li>
          ))}
        </ol>
      ) : (
        <p className="form-hint">{course.unpublished ? "排课尚未发布。" : "学校暂未提供上课安排。"}</p>
      )}
    </>
  );
}

function Courses({ semesterId }: { semesterId: number }) {
  const resource = useApiResource(withQuery("api/academic/courses", { semester_id: semesterId }), {
    validate: validCourses,
  });
  const [selected, setSelected] = useState<Course | null>(null);
  if (selected)
    return <CourseDetails course={selected} semesterId={semesterId} goBack={() => setSelected(null)} />;
  return (
    <ResourceView resource={resource} mobileFallback={fallback}>
      {({ courses }) => {
        const pending = courses.filter((c) => c.unpublished).length;
        if (!courses.length) return <p className="form-hint">该学期暂无课程。</p>;
        return (
          <>
            <p className="form-hint">
              共 {courses.length} 门课程{pending > 0 && ` · ${pending} 门排课未发布`}
            </p>
            <div className="term-rows" aria-label="学期课程列表">
              {courses.map((c) => (
                <button key={c.lesson_id} onClick={() => setSelected(c)}>
                  <span>
                    <strong>{c.name}</strong>
                    <small>{[c.code, c.teachers.join("、")].filter(Boolean).join(" · ")}</small>
                  </span>
                  <span className="term-count">
                    {c.unpublished
                      ? "排课未发布"
                      : c.meetings.length
                        ? `${c.meetings.length} 次课`
                        : "暂无安排"}
                  </span>
                  <ChevronRight />
                </button>
              ))}
            </div>
          </>
        );
      }}
    </ResourceView>
  );
}

function Calendar({ schedule: s, onClose }: { schedule: ScheduleState; onClose: () => void }) {
  const resource = useApiResource(withQuery("api/academic/calendar", { semester_id: s.semesterId }), {
    validate: validCalendar,
  });
  const { rememberWeeks } = s;
  useEffect(() => {
    if (resource.data) rememberWeeks(resource.data.weeks);
  }, [resource.data, rememberWeeks]);
  return (
    <ResourceView resource={resource} mobileFallback={fallback}>
      {(cal) => {
        const start = T.parseISODate(cal.start)!;
        const offset = cal.sunday_first ? start.getDay() : T.dayIndex(start);
        const anchor = T.addDays(start, -offset);
        const end = T.parseISODate(cal.end)!;
        return (
          <>
            <p className="form-hint">
              {cal.start} 至 {cal.end} · 共 {cal.weeks} 周
            </p>
            <div className="term-weeks" aria-label="教学周">
              {Array.from({ length: cal.weeks }, (_, i) => {
                const first = T.addDays(anchor, i * 7);
                const last = T.addDays(first, 6);
                const current = T.daysBetween(first, s.now) >= 0 && T.daysBetween(first, s.now) < 7;
                return (
                  <button
                    key={i}
                    aria-current={current ? "date" : undefined}
                    disabled={!s.timetable}
                    onClick={() => {
                      s.change({ week: i + 1, view: "week" });
                      onClose();
                    }}
                  >
                    第 {i + 1} 周
                    <small>
                      {T.monthDay(first < start ? start : first)}–{T.monthDay(last > end ? end : last)}
                    </small>
                  </button>
                );
              })}
            </div>
            <h3>校历事项</h3>
            {cal.events.length ? (
              <ul className="term-rows">
                {cal.events.map((e, i) => (
                  <li key={i}>
                    <strong>{e.name}</strong>
                    <span>
                      {e.start}
                      {e.start !== e.end && ` 至 ${e.end}`}
                    </span>
                  </li>
                ))}
              </ul>
            ) : (
              <p className="form-hint">学校暂未发布本学期校历事项。</p>
            )}
          </>
        );
      }}
    </ResourceView>
  );
}

function PendingTasks() {
  const resource = useApiResource("api/academic/todos", { validate: validTodos });
  return (
    <ResourceView resource={resource} mobileFallback={fallback}>
      {({ todos }) => (
        <>
          <p className="form-hint">当前账号的教务待办，不按学期筛选。</p>
          {todos.length ? (
            <ul className="term-rows">
              {todos.map((task, i) => (
                <li key={i}>
                  <strong>{task.name}</strong>
                  <span>{task.count} 项</span>
                </li>
              ))}
            </ul>
          ) : (
            <p>暂无待办事项。</p>
          )}
          <p className="form-hint">如需办理，请打开今日校园 → （新）本科生教务 → 待办。</p>
        </>
      )}
    </ResourceView>
  );
}

export function SemesterDialog({ schedule, onClose }: { schedule: ScheduleState; onClose: () => void }) {
  const [tab, setTab] = useState("学期课程");
  return (
    <Modal title="学期总览" className="term-dialog" onClose={onClose}>
      <h2>学期总览</h2>
      {tab !== "待办" && <p className="form-hint">{schedule.timetable?.semester_name}</p>}
      <div className="segmented" role="group" aria-label="学期总览">
        {["学期课程", "校历", "待办"].map((name) => (
          <button
            key={name}
            className={tab === name ? "active" : ""}
            aria-pressed={tab === name}
            onClick={() => setTab(name)}
          >
            {name}
          </button>
        ))}
      </div>
      {tab === "学期课程" ? (
        <Courses semesterId={schedule.semesterId} />
      ) : tab === "校历" ? (
        <Calendar schedule={schedule} onClose={onClose} />
      ) : (
        <PendingTasks />
      )}
    </Modal>
  );
}
