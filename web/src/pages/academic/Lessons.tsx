import { useState } from "react";
import { Search } from "lucide-react";
import { withQuery } from "../../api";
import { EmptyState, Toggle } from "../../components/UI";
import type { Me } from "../../types";
import { AcademicPanel, SemesterSelect, useResource } from "./resource";

interface Lesson {
  id: number;
  code: string;
  course_name: string;
  remaining: number | null;
  schedule: string;
  department: string;
  teachers: string[];
  credits: number | null;
  exam_mode: string;
  has_conflict: boolean;
  conflicts: string[];
}

function LessonCard({ lesson }: { lesson: Lesson }) {
  const remaining = lesson.remaining;
  return (
    <article className="lesson-result">
      <div className="lesson-result-title">
        <strong>{lesson.course_name}</strong>
        <code>{lesson.code}</code>
        <span className={remaining == null ? "muted-text" : remaining > 0 ? "success-text" : "danger-text"}>
          {remaining == null ? "人数待定" : `余量 ${remaining}`}
        </span>
      </div>
      <p>{lesson.schedule || "排课待定"}</p>
      <div className="lesson-meta">
        <span>{lesson.department}</span>
        <span>{lesson.teachers.join("、")}</span>
        <span>{lesson.credits ?? "—"} 学分</span>
        <span>{lesson.exam_mode}</span>
      </div>
      {lesson.has_conflict && <p className="conflict-note">与本人课表冲突 · {lesson.conflicts.join("、")}</p>}
    </article>
  );
}

export function Lessons({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const [input, setInput] = useState("");
  const [query, setQuery] = useState("");
  const [available, setAvailable] = useState(false);
  const [noConflict, setNoConflict] = useState(false);
  const resource = useResource<{ lessons: Lesson[] }>(
    withQuery("api/lessons", {
      semester_id: semester,
      q: query,
      available_only: available ? 1 : null,
      no_conflict: noConflict ? 1 : null,
    }),
  );
  const reset = () => {
    setInput("");
    setQuery("");
    setAvailable(false);
    setNoConflict(false);
  };
  return (
    <AcademicPanel
      title="全校开课查询"
      description="查看课程余量及与本人课表冲突的时段"
      resource={resource}
      toolbar={
        <>
          <div className="academic-toolbar">
            <SemesterSelect me={me} value={semester} onChange={setSemester} />
            <form
              className="search-form"
              role="search"
              onSubmit={(event) => {
                event.preventDefault();
                if (query === input.trim()) resource.retry();
                else setQuery(input.trim());
              }}
            >
              <input
                className="input"
                type="search"
                aria-label="搜索课程、代码、教师或班级"
                maxLength={80}
                value={input}
                onChange={(e) => setInput(e.target.value)}
                placeholder="课程名 / 代码 / 教师 / 班级"
              />
              <button className="button primary" disabled={resource.pending && query === input.trim()}>
                <Search />
                搜索
              </button>
            </form>
          </div>
          <div className="filter-row">
            <Toggle checked={available} onChange={setAvailable} label="只看有余量" />
            <Toggle checked={noConflict} onChange={setNoConflict} label="排除课表冲突" />
            {(query || available || noConflict) && (
              <button className="button ghost" onClick={reset}>
                清空筛选
              </button>
            )}
            {resource.data && (
              <span role="status">
                {query && `“${query}” · `}
                {resource.data.lessons.length} 个教学班
              </span>
            )}
          </div>
        </>
      }
    >
      {({ lessons }) =>
        lessons.length ? (
          <div className="academic-card-list">
            {lessons.map((item) => (
              <LessonCard lesson={item} key={item.id} />
            ))}
          </div>
        ) : (
          <EmptyState icon={<Search />} title="没有符合条件的课程" text="尝试其他关键词或放宽筛选条件。" />
        )
      }
    </AcademicPanel>
  );
}
