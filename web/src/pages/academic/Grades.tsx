import { useState } from "react";
import { Download, GraduationCap } from "lucide-react";
import { withQuery } from "../../api";
import { EmptyState, Modal } from "../../components/UI";
import type { Me } from "../../types";
import { gradesCsv, gradeStatus } from "./helpers.js";
import { AcademicPanel, Metric, Refresh, ResourceView, SemesterSelect, useResource } from "./resource";

export interface Grade {
  id: number;
  course_code: string;
  course_name: string;
  minor_course_name: string | null;
  lesson_code: string;
  course_property: string;
  credits: number | null;
  grade: string | number | null;
  grade_point: number | null;
  passed: boolean;
  published: boolean;
  process_available: boolean;
  process_lesson_id: number | null;
  process_grade_type_id: number | null;
}

interface Stats {
  published: number;
  passed_credits: number;
  weighted_grade_point: number | null;
  failed_count: number;
  calculation_note: string;
}

interface ProcessGrade {
  lesson: string | null;
  titles: string[];
  rows: string[][];
}

function exportGrades(semester: number, grades: Grade[]) {
  const file = new Blob(["\ufeff", gradesCsv(grades)], { type: "text/csv;charset=utf-8" });
  const link = document.createElement("a");
  link.href = URL.createObjectURL(file);
  link.download = `成绩-${semester}.csv`;
  link.click();
  window.setTimeout(() => URL.revokeObjectURL(link.href), 1000);
}

function ProcessDetails({ grade, onClose }: { grade: Grade; onClose: () => void }) {
  const resource = useResource<ProcessGrade>(
    withQuery("api/grades/process", {
      lesson_id: grade.process_lesson_id,
      grade_type_id: grade.process_grade_type_id,
    }),
  );
  const title = `${grade.course_name} · 成绩明细`;
  return (
    <Modal title={title} onClose={onClose} className="academic-modal" wide>
      <h2>{title}</h2>
      <ResourceView resource={resource}>
        {(process) => (
          <>
            {process.lesson && <p className="modal-subtitle">{process.lesson}</p>}
            {process.rows.length ? (
              <div className="table-scroll" role="region" aria-label="成绩明细" tabIndex={0}>
                <table className="data-table">
                  <thead>
                    <tr>
                      {process.titles.map((cell, i) => (
                        <th scope="col" key={i}>
                          {cell}
                        </th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {process.rows.map((row, i) => (
                      <tr key={i}>
                        {row.map((cell, j) => (
                          <td key={j}>{cell || "—"}</td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            ) : (
              <p className="muted-text">教务系统暂未提供成绩明细。</p>
            )}
          </>
        )}
      </ResourceView>
    </Modal>
  );
}

function GradeTable({ grades }: { grades: Grade[] }) {
  const [selected, setSelected] = useState<Grade | null>(null);
  if (!grades.length)
    return (
      <EmptyState icon={<GraduationCap />} title="本学期暂无成绩" text="可切换学期，或在成绩发布后刷新。" />
    );
  return (
    <>
      <div className="table-scroll" role="region" aria-label="学期成绩" tabIndex={0}>
        <table className="data-table grade-table">
          <thead>
            <tr>
              {["课程", "学分", "成绩", "绩点", "状态", "明细"].map((label) => (
                <th key={label} scope="col">
                  {label}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {grades.map((item) => (
              <tr key={item.id}>
                <td>
                  <strong>{item.course_name}</strong>
                  {item.minor_course_name && <small>{item.minor_course_name}</small>}
                  <code>{[item.course_code, item.lesson_code].filter(Boolean).join(" · ")}</code>
                </td>
                <td data-label="学分">{item.credits ?? "—"}</td>
                <td data-label="成绩">{item.published ? (item.grade ?? "—") : "—"}</td>
                <td data-label="绩点">{item.published ? (item.grade_point ?? "—") : "—"}</td>
                <td
                  data-label="状态"
                  className={!item.published ? "muted-text" : item.passed ? "success-text" : "danger-text"}
                >
                  {gradeStatus(item)}
                </td>
                <td>
                  {item.process_available && item.process_lesson_id && item.process_grade_type_id ? (
                    <button
                      className="button tertiary"
                      aria-label={`查看${item.course_name}成绩明细`}
                      onClick={() => setSelected(item)}
                    >
                      查看
                    </button>
                  ) : (
                    "—"
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {selected && <ProcessDetails grade={selected} onClose={() => setSelected(null)} />}
    </>
  );
}

function GradeTrend() {
  const resource = useResource<{ trend: (Stats & { semester_id: number; semester_name: string })[] }>(
    "api/grades/trend",
  );
  return (
    <section>
      <header className="subsection-head">
        <div>
          <h3>学期趋势</h3>
          <p>同步时会逐学期读取成绩，可能需要一点时间。</p>
        </div>
        <Refresh resource={resource} label="同步趋势" />
      </header>
      <ResourceView resource={resource}>
        {({ trend }) =>
          trend.length ? (
            <div className="trend-list">
              {trend.map((item) => (
                <div key={item.semester_id}>
                  <span>{item.semester_name}</span>
                  <i>
                    <b
                      style={{
                        width: `${Math.max(0, Math.min(100, (item.weighted_grade_point ?? 0) * 20))}%`,
                      }}
                    />
                  </i>
                  <strong>{item.weighted_grade_point ?? "—"}</strong>
                  <small>{item.passed_credits} 学分</small>
                </div>
              ))}
            </div>
          ) : (
            <p className="muted-text">尚无已同步的学期。</p>
          )
        }
      </ResourceView>
    </section>
  );
}

export function Grades({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const resource = useResource<{ grades: Grade[]; stats: Stats }>(
    withQuery("api/grades", { semester_id: semester }),
  );
  const { data, pending } = resource;
  return (
    <AcademicPanel
      title="成绩中心"
      description="按学期查看成绩、学分和绩点"
      resource={resource}
      actions={
        <button
          className="button secondary"
          disabled={pending || !data?.grades.length}
          onClick={() => data && exportGrades(semester, data.grades)}
        >
          <Download />
          导出 CSV
        </button>
      }
      toolbar={
        <div className="academic-toolbar">
          <SemesterSelect me={me} value={semester} onChange={setSemester} />
          {data && !data.stale && !resource.error && (
            <span>{data.cached ? "已使用加密缓存" : "已从教务更新"}</span>
          )}
        </div>
      }
    >
      {({ stats, grades }) => (
        <>
          <div className="metric-grid">
            <Metric label="已发布" value={stats.published} suffix="门" />
            <Metric label="获得学分" value={stats.passed_credits} />
            <Metric label="学分绩点" value={stats.weighted_grade_point} />
            <Metric label="未通过" value={stats.failed_count} suffix="门" />
          </div>
          <GradeTable grades={grades} />
          <p className="form-hint">{stats.calculation_note}</p>
          <GradeTrend />
        </>
      )}
    </AcademicPanel>
  );
}
