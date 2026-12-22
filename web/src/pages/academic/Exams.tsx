import { useEffect, useState } from "react";
import { CalendarCheck, Clock3, MapPin } from "lucide-react";
import { EmptyState } from "../../components/UI";
import { AcademicPanel, useResource } from "./resource";
import { examCountdown } from "./helpers.js";

interface Exam {
  course: string;
  type: string;
  status: string;
  time: string;
  start_at: string | null;
  end_at: string | null;
  campus: string;
  room: string;
  building: string;
  seat_no?: string | number | null;
  finished: boolean;
}

interface ExamData {
  exams: Exam[];
  semester_groups?: {
    semester_id: number;
    semester_name: string;
    start_date: string;
    end_date: string;
    exams: Exam[];
  }[];
  ungrouped_exams?: Exam[];
}

function examLocation(exam: Exam) {
  return [...new Set([exam.campus, exam.building, exam.room].filter(Boolean))].join(" · ") || "地点待定";
}

function NextExam({ exam, now }: { exam: Exam; now: number }) {
  return (
    <article className="next-exam-card">
      <div>
        <div className="next-exam-label">
          下一场考试 · {exam.type || "考试"}
          {exam.status && ` · ${exam.status}`}
        </div>
        <h3>{exam.course}</h3>
        <p>
          <Clock3 />
          {exam.time || "时间待定"}
        </p>
        <p>
          <MapPin />
          {examLocation(exam)}
          {exam.seat_no != null && ` · 座位 ${exam.seat_no}`}
        </p>
      </div>
      <strong>{examCountdown(exam.start_at, now)}</strong>
    </article>
  );
}

function ExamCards({ items }: { items: Exam[] }) {
  return (
    <div className="academic-card-list">
      {items.map((item, index) => (
        <article className="academic-item" key={`${item.course}-${item.time}-${index}`}>
          <div>
            <strong>{item.course}</strong>
            <span className="exam-tag">{item.type || "考试"}</span>
            <p>
              <Clock3 />
              {item.time || "时间待定"}
            </p>
          </div>
          <div>
            <p>
              <MapPin />
              {examLocation(item)}
              {item.seat_no != null && ` · 座位 ${item.seat_no}`}
            </p>
            {item.status && <small>{item.status}</small>}
          </div>
        </article>
      ))}
    </div>
  );
}

function History({ data }: { data: ExamData }) {
  const { semester_groups: groups = [], ungrouped_exams: other = [] } = data;
  if (!data.exams.length)
    return <EmptyState icon={<CalendarCheck />} title="暂无考试记录" text="学校发布考试安排后可刷新查看。" />;
  if (!groups.length && !other.length) return <ExamCards items={[...data.exams].reverse()} />;
  return (
    <div className="exam-semester-groups">
      {groups.map((group) => (
        <section key={group.semester_id}>
          <div className="exam-semester-head">
            <div>
              <h3>{group.semester_name}</h3>
              <p>
                {group.start_date} 至 {group.end_date}
              </p>
            </div>
            <span>{group.exams.length} 场考试</span>
          </div>
          <ExamCards items={[...group.exams].reverse()} />
        </section>
      ))}
      {other.length > 0 && (
        <section>
          <div className="exam-semester-head">
            <div>
              <h3>未匹配学期</h3>
              <p>考试日期缺失，或不在已获取的学期范围内</p>
            </div>
            <span>{other.length} 场考试</span>
          </div>
          <ExamCards items={[...other].reverse()} />
        </section>
      )}
    </div>
  );
}

function ExamList({ data }: { data: ExamData }) {
  const [history, setHistory] = useState(false);
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 60_000);
    return () => window.clearInterval(timer);
  }, []);

  // The server's cached "finished" flag may predate the end of the exam.
  const upcoming = data.exams
    .filter((exam) => !exam.finished && !(exam.end_at && Date.parse(exam.end_at) <= now))
    .sort(
      (a, b) =>
        (a.start_at ? Date.parse(a.start_at) : Infinity) - (b.start_at ? Date.parse(b.start_at) : Infinity),
    );
  const next = upcoming.find((item) => item.start_at && Number.isFinite(Date.parse(item.start_at)));
  const later = upcoming.filter((item) => item !== next);

  return (
    <>
      <div className="academic-toolbar">
        <div className="segmented" role="group" aria-label="考试范围">
          <button
            className={!history ? "active" : ""}
            aria-pressed={!history}
            onClick={() => setHistory(false)}
          >
            未结束
          </button>
          <button className={history ? "active" : ""} aria-pressed={history} onClick={() => setHistory(true)}>
            全部历史
          </button>
        </div>
        <span>
          共 {data.exams.length} 场 · 未结束 {upcoming.length} 场
        </span>
      </div>
      {!history && next && <NextExam exam={next} now={now} />}
      {history ? (
        <History data={data} />
      ) : (
        <>
          {later.length > 0 && <ExamCards items={later} />}
          {!upcoming.length && (
            <EmptyState
              icon={<CalendarCheck />}
              title="暂无未结束的考试"
              text="学校发布考试安排后可刷新查看。"
            />
          )}
        </>
      )}
      <p className="form-hint">如果已订阅 ICS 日历，刷新考试安排后，日历也会同步更新。</p>
    </>
  );
}

export function Exams() {
  const resource = useResource<ExamData>("api/exams");
  return (
    <AcademicPanel title="考试安排" description="查看考试时间、考场和座位号" resource={resource}>
      {(data) => <ExamList data={data} />}
    </AcademicPanel>
  );
}
