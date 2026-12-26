import { useState } from "react";
import { Search } from "lucide-react";
import { withQuery } from "../../api";
import { useApiResource } from "../../lib/useApiResource";
import { ResourceView } from "../academic/resource";

type Classmate = { name: string; student_code: string | null; position: number; adminclass?: string | null };
type Roster = { classmates: Classmate[] };
const mobileFallback = "可在今日校园的「（新）本科生教务」中打开课表，点课程详情里的「同学」查看。";

function validRoster(data: Roster) {
  return (
    Array.isArray(data.classmates) &&
    data.classmates.every(
      (row) =>
        typeof row?.name === "string" &&
        (row.student_code == null || typeof row.student_code === "string") &&
        (row.adminclass == null || typeof row.adminclass === "string") &&
        Number.isSafeInteger(row.position) &&
        row.position > 0,
    )
  );
}

export function Classmates({ lessonId, semesterId }: { lessonId: number | null; semesterId: number }) {
  const path =
    lessonId == null ? null : withQuery(`api/lessons/${lessonId}/classmates`, { semester_id: semesterId });
  // 查名单前要依次核对电脑端和移动端选课，首次还需统一认证。给整条请求留出时间，低于站点 90 秒代理超时。
  const resource = useApiResource<Roster>(path, { validate: validRoster, timeoutMs: 75_000 });
  if (lessonId == null) return null;
  return (
    <section className="classmates" aria-label="同班同学">
      <ResourceView
        resource={resource}
        mobileFallback={mobileFallback}
        loadingText="正在核对选课并读取名单，可能需要几十秒。"
      >
        {({ classmates }) =>
          classmates.length ? (
            <RosterTable classmates={classmates} />
          ) : (
            <p className="form-hint" role="status">
              当前未能读取名单。{mobileFallback}
            </p>
          )
        }
      </ResourceView>
    </section>
  );
}

function RosterTable({ classmates }: Roster) {
  const [query, setQuery] = useState("");
  const keyword = query.trim().toLowerCase();
  const matches = classmates.filter(
    ({ name, student_code, adminclass }) =>
      name.toLowerCase().includes(keyword) ||
      student_code?.toLowerCase().includes(keyword) ||
      adminclass?.toLowerCase().includes(keyword),
  );
  const hasPositions = classmates.some(({ student_code }) => !student_code?.trim());
  const hasClass = classmates.some(({ adminclass }) => adminclass?.trim());
  return (
    <>
      <div className="classmates-tools">
        <label className="search-field">
          <Search />
          <input
            type="search"
            aria-label={hasClass ? "搜索姓名、学号或行政班" : "搜索姓名或学号"}
            placeholder={hasClass ? "姓名、学号、班级" : "搜索姓名或学号"}
            autoComplete="off"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
          />
        </label>
        <span className="form-hint" role="status">
          {keyword ? `${matches.length} / ${classmates.length} 人` : `共 ${classmates.length} 人`}
        </span>
      </div>
      {hasPositions && <p className="form-hint">未提供学号时，序号按教务名单原始顺序显示。</p>}
      {matches.length ? (
        <div className="table-scroll" role="region" aria-label="同学名单" tabIndex={0} key={keyword}>
          <table className={hasClass ? "data-table with-adminclass" : "data-table"}>
            <thead>
              <tr>
                <th scope="col">姓名</th>
                {hasClass && <th scope="col">行政班</th>}
                <th scope="col">{hasPositions ? "学号 / 序号" : "学号"}</th>
              </tr>
            </thead>
            <tbody>
              {matches.map(({ name, student_code, position, adminclass }) => (
                <tr key={position}>
                  <td>{name}</td>
                  {hasClass && <td>{adminclass?.trim() || "—"}</td>}
                  <td>{student_code?.trim() || `序号 ${position}`}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <p className="form-hint">没有找到匹配的同学。</p>
      )}
    </>
  );
}
