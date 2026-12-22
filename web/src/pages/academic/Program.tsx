import { useState } from "react";
import { Check, ChevronDown } from "lucide-react";
import { EmptyState } from "../../components/UI";
import { AcademicPanel, Metric, useResource } from "./resource";

interface Course {
  code: string;
  name: string;
  credits: number | null;
}

interface ProgramCourse extends Course {
  grade: string | null;
  term: string | null;
  final_result: string;
  result: string;
  system_result: string;
  substitutes: Course[];
}

interface Incomplete {
  name: string;
  failed_credits: number | null;
  courses: Course[];
  children: Incomplete[];
}

interface Progress {
  summary: {
    passedCredits: number | null;
    failedCredits: number | null;
    recognizedCredits: number | null;
    inCredits: number | null;
    takingCredits: number | null;
  };
  modules: { name: string; courses: ProgramCourse[] }[];
  incomplete: Incomplete | null;
  note: string;
}

const FILTERS = [
  ["all", "全部"],
  ["passed", "已完成"],
  ["taking", "在修"],
  ["failed", "未通过"],
  ["unrepaired", "未修"],
] as const;
type Filter = (typeof FILTERS)[number][0];
type Status = Exclude<Filter, "all"> | "recognized" | "pending";

const STATUS: Record<string, { id: Status; label: string }> = {
  PASSED: { id: "passed", label: "已完成" },
  TAKING: { id: "taking", label: "在修" },
  FAILED: { id: "failed", label: "未通过" },
  UNREPAIRED: { id: "unrepaired", label: "未修" },
  RECOGNIZED: { id: "recognized", label: "已认定" },
  SKIP: { id: "recognized", label: "免修" },
  EXEMPT: { id: "recognized", label: "免修" },
};

function statusOf(course: ProgramCourse) {
  const code = course.final_result || course.result || course.system_result;
  return STATUS[code] || { id: "pending", label: "状态待确认" };
}

function programTerm(term: string | null) {
  if (!term) return "未指定";
  const labels = String(term)
    .split(",")
    .map((part) => {
      const match = /^TERM_(\d+)$/i.exec(part.trim());
      return match ? `第 ${Number(match[1])} 学期` : "学期待确认";
    });
  return [...new Set(labels)].join("、");
}

function CourseDetails({ course }: { course: ProgramCourse }) {
  const status = statusOf(course);
  return (
    <article className="program-course">
      <div className="program-course-head">
        <div>
          <strong>{course.name}</strong>
          <code>{course.code}</code>
        </div>
        <span className={`program-status ${status.id}`}>{status.label}</span>
      </div>
      <div className="program-course-meta">
        <span>
          <small>学分</small>
          {course.credits ?? "—"}
        </span>
        <span>
          <small>成绩</small>
          {course.grade ?? "未出成绩"}
        </span>
        <span>
          <small>建议修读</small>
          {programTerm(course.term)}
        </span>
      </div>
      {course.substitutes.length > 0 && (
        <p>可替代课程 · {course.substitutes.map((x) => x.name).join("、")}</p>
      )}
    </article>
  );
}

function IncompleteModule({ module }: { module: Incomplete }) {
  return (
    <div className="incomplete-module">
      <div className="incomplete-title">
        <strong>{module.name || "全部模块"}</strong>
        <span>{module.failed_credits ?? 0} 学分</span>
      </div>
      {module.courses.map((course, i) => (
        <p key={`${course.code}-${i}`}>
          <code>{course.code}</code>
          {course.name}
          <span>{course.credits ?? "—"} 学分</span>
        </p>
      ))}
      {module.children.map((child, i) => (
        <IncompleteModule key={`${child.name}-${i}`} module={child} />
      ))}
    </div>
  );
}

function ProgramDetails({ data }: { data: Progress }) {
  const [filter, setFilter] = useState<Filter>("all");
  const { summary, modules, incomplete } = data;
  const courses = modules.flatMap((module) => module.courses);
  const taking = courses.filter((course) => statusOf(course).id === "taking");
  // Older cached reports may omit the total even though the individual courses are present.
  const reported = [summary.inCredits, summary.takingCredits].find((value) => value != null && value > 0);
  const takingCredits =
    reported ??
    (taking.length
      ? taking.reduce((total, course) => total + (course.credits ?? 0), 0)
      : (summary.inCredits ?? summary.takingCredits));
  const visible = modules
    .map((module, index) => ({
      name: module.name || `模块 ${index + 1}`,
      index,
      total: module.courses.length,
      courses: module.courses.filter((course) => filter === "all" || statusOf(course).id === filter),
    }))
    .filter((module) => module.courses.length > 0);

  return (
    <>
      <div className="metric-grid">
        <Metric label="已完成学分" value={summary.passedCredits} />
        <Metric label="未通过学分" value={summary.failedCredits} />
        <Metric label={`在修学分${taking.length ? `（${taking.length} 门）` : ""}`} value={takingCredits} />
        <Metric label="认定学分" value={summary.recognizedCredits} />
      </div>
      <div className="program-status-filters" role="group" aria-label="按课程状态筛选">
        {FILTERS.map(([id, label]) => (
          <button key={id} aria-pressed={filter === id} onClick={() => setFilter(id)}>
            <span>{label}</span>
            <strong>
              {id === "all" ? courses.length : courses.filter((c) => statusOf(c).id === id).length}
            </strong>
          </button>
        ))}
      </div>
      <div className="program-layout">
        <section>
          <h3>培养方案模块</h3>
          {visible.map((module) => (
            <details className="program-module" key={module.index}>
              <summary>
                <strong>{module.name}</strong>
                <span>
                  {filter !== "all" && `${module.courses.length} / `}
                  {module.total} 门
                </span>
                <ChevronDown />
              </summary>
              <div>
                {module.courses.map((course, j) => (
                  <CourseDetails course={course} key={`${course.code}-${j}`} />
                ))}
              </div>
            </details>
          ))}
          {!visible.length && (
            <EmptyState icon={<Check />} title="此状态下暂无课程" text="切换到其他状态查看。" />
          )}
        </section>
        <section>
          <h3>学校未完成清单</h3>
          <p className="program-incomplete-note">包含学校判定为未修、在修或未通过的课程。</p>
          {incomplete ? (
            <IncompleteModule module={incomplete} />
          ) : (
            <EmptyState icon={<Check />} title="暂无未完成清单" text="以学校系统检查为准。" />
          )}
        </section>
      </div>
    </>
  );
}

export function Program() {
  const resource = useResource<Progress>("api/program-completion");
  return (
    <AcademicPanel title="毕业进度" description={resource.data?.note} resource={resource}>
      {(data) => <ProgramDetails data={data} />}
    </AcademicPanel>
  );
}
