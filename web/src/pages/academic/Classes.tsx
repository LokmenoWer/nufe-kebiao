import { useEffect, useState } from "react";
import { Search, Star, UsersRound, X } from "lucide-react";
import { api, errorMessage, withQuery } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { EmptyState, Spinner, cx } from "../../components/UI";
import { WEEKDAY_LONG } from "../../lib/time.js";
import type { Activity, Me } from "../../types";
import { commonFreeSlots } from "./helpers.js";
import { AcademicPanel, Refresh, ResourceView, SemesterSelect, useResource } from "./resource";

interface ClassInfo {
  id: number;
  name: string;
  code: string;
  grade: string;
  student_count: number | null;
}
interface ClassSchedule {
  adminclass: ClassInfo;
  current_week: number | null;
  week_indices: number[];
  activities: Activity[];
  count: number;
}

const FAVORITES = "kb_class_favorites";
const MAX_FAVORITES = 4;

function readFavorites(): number[] {
  try {
    const parsed: unknown = JSON.parse(localStorage.getItem(FAVORITES) || "[]");
    if (Array.isArray(parsed)) {
      return [...new Set(parsed.filter((id) => Number.isSafeInteger(id) && id > 0))].slice(0, MAX_FAVORITES);
    }
  } catch {
    // Storage can be unavailable in private browsing.
  }
  return [];
}

function timetablePath(id: number, semester: number) {
  return withQuery(`api/adminclasses/${id}/timetable`, { semester_id: semester });
}

function Comparison({
  favorites,
  semester,
  onClose,
}: {
  favorites: number[];
  semester: number;
  onClose: () => void;
}) {
  const [tables, setTables] = useState<ClassSchedule[]>([]);
  const [error, setError] = useState("");
  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    Promise.all(favorites.map((id) => api.get<ClassSchedule>(timetablePath(id, semester), { signal })))
      .then((data) => {
        if (!signal.aborted) setTables(data);
      })
      .catch((error) => {
        if (!signal.aborted) setError(errorMessage(error));
      });
    return () => controller.abort();
  }, [semester, favorites]);

  const week = Number(tables[0]?.current_week) || 1;
  const free = commonFreeSlots(tables, week);
  return (
    <div className="comparison-result" role="status">
      <button className="icon-button" aria-label="关闭比较" onClick={onClose}>
        <X />
      </button>
      {error ? (
        <p className="form-error">{error}</p>
      ) : !tables.length ? (
        <p>
          <Spinner />
          正在比较课表…
        </p>
      ) : (
        <>
          <h3>第 {week} 周 · 收藏班级的共同空档</h3>
          <p>{tables.map((table) => table.adminclass.name).join("、")}</p>
          {free.length ? (
            free.map((item) => (
              <p key={item.day}>
                <strong>{item.day}</strong> 第 {item.free.join("、")} 节
              </p>
            ))
          ) : (
            <p>本周没有共同空档。</p>
          )}
        </>
      )}
    </div>
  );
}

function ClassTimetable({
  me,
  item,
  favorite,
  onFavorite,
}: {
  me: Me;
  item: ClassInfo;
  favorite: boolean;
  onFavorite: () => void;
}) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const [chosenWeek, setChosenWeek] = useState<number | null>(null);
  const resource = useResource<ClassSchedule>(timetablePath(item.id, semester));
  const { data } = resource;
  const weeks = (data?.week_indices ?? []).map(Number).filter((week) => Number.isInteger(week) && week > 0);
  const week = chosenWeek ?? (Number(data?.current_week) || weeks[0] || 1);
  const activities = data?.activities.filter((x) => x.weekIndexes.includes(week)) ?? [];

  return (
    <>
      <header className="class-schedule-head">
        <div>
          <h3>{item.name}</h3>
          <p>
            {item.code}
            {data && ` · ${data.count} 个教学班`}
          </p>
        </div>
        <button
          className={favorite ? "button primary" : "button secondary"}
          onClick={onFavorite}
          aria-pressed={favorite}
        >
          <Star />
          {favorite ? "已收藏" : "收藏"}
        </button>
      </header>
      <div className="academic-toolbar">
        <SemesterSelect
          me={me}
          value={semester}
          onChange={(value) => {
            setSemester(value);
            setChosenWeek(null);
          }}
        />
        {data && (
          <select
            className="select"
            value={week}
            onChange={(e) => setChosenWeek(Number(e.target.value))}
            aria-label="选择周次"
          >
            {[...new Set([...weeks, week])]
              .sort((a, b) => a - b)
              .map((x) => (
                <option key={x} value={x}>
                  第 {x} 周
                </option>
              ))}
          </select>
        )}
        <Refresh resource={resource} />
      </div>
      <ResourceView resource={resource}>
        {() => (
          <div className="class-week-list">
            {WEEKDAY_LONG.map((day, index) => {
              const rows = activities
                .filter((x) => x.weekday === index + 1)
                .sort((a, b) => a.startUnit - b.startUnit);
              return (
                <section key={day}>
                  <h4>{day}</h4>
                  {rows.length ? (
                    rows.map((item, i) => (
                      <article key={i}>
                        <span>
                          第 {item.startUnit}–{item.endUnit} 节
                          <small>
                            {item.startTime}–{item.endTime}
                          </small>
                        </span>
                        <strong>{item.courseName}</strong>
                        <p>
                          {[item.campus, item.room, item.teachers?.join("、")].filter(Boolean).join(" · ")}
                        </p>
                      </article>
                    ))
                  ) : (
                    <p className="muted-text">无课</p>
                  )}
                </section>
              );
            })}
          </div>
        )}
      </ResourceView>
    </>
  );
}

export function Classes({ me }: { me: Me }) {
  const [grade, setGrade] = useState(String(new Date().getFullYear() - 2));
  const [input, setInput] = useState(grade);
  const [filter, setFilter] = useState("");
  const [selected, setSelected] = useState<number | null>(null);
  const [favorites, setFavorites] = useState(readFavorites);
  const [compare, setCompare] = useState(false);
  const resource = useResource<{ adminclasses: ClassInfo[] }>(withQuery("api/adminclasses", { grade }));
  const { toast } = useFeedback();
  const toggleFavorite = (id: number) => {
    const next = favorites.includes(id) ? favorites.filter((x) => x !== id) : [...favorites, id];
    if (next.length > MAX_FAVORITES) return toast(`最多收藏 ${MAX_FAVORITES} 个班级`, "info");
    setFavorites(next);
    setCompare(false);
    try {
      localStorage.setItem(FAVORITES, JSON.stringify(next));
    } catch {
      toast("浏览器无法保存收藏，离开本页后将重置", "info");
    }
  };
  const item = resource.data?.adminclasses.find((x) => x.id === selected);
  const matches =
    resource.data?.adminclasses.filter((x) =>
      `${x.name} ${x.code}`.toLowerCase().includes(filter.trim().toLowerCase()),
    ) ?? [];
  return (
    <AcademicPanel
      title="全校行政班课表"
      description={`已收藏 ${favorites.length} / ${MAX_FAVORITES} 个班级，收藏至少两个即可比较共同空档。`}
      resource={resource}
      actions={
        <button
          className="button secondary"
          disabled={favorites.length < 2}
          aria-pressed={compare}
          onClick={() => setCompare(!compare)}
        >
          <UsersRound />
          {compare ? "收起比较" : "比较收藏班级"}
        </button>
      }
      toolbar={
        <>
          {compare && (
            <Comparison
              semester={me.current_semester_id}
              favorites={favorites}
              onClose={() => setCompare(false)}
            />
          )}
          <div className="academic-toolbar">
            <form
              className="search-form"
              role="search"
              onSubmit={(event) => {
                event.preventDefault();
                setSelected(null);
                setFilter("");
                if (input === grade) resource.retry();
                else setGrade(input);
              }}
            >
              <input
                className="input"
                aria-label="入学年级"
                inputMode="numeric"
                maxLength={4}
                pattern="[0-9]{4}"
                value={input}
                onChange={(e) => setInput(e.target.value)}
                placeholder="入学年级，留空查全部"
              />
              <button className="button primary">
                <Search />
                搜索班级
              </button>
            </form>
            <input
              className="input"
              type="search"
              aria-label="筛选班级名称或代码"
              placeholder="筛选班级名称或代码"
              value={filter}
              onChange={(e) => setFilter(e.target.value)}
            />
          </div>
        </>
      }
    >
      {() => (
        <div className="class-browser">
          <div className="class-list">
            {!matches.length && <p className="muted-text">没有匹配的班级，请更换年级或关键词。</p>}
            {matches.map((row) => {
              const favorite = favorites.includes(row.id);
              return (
                <div key={row.id} className={cx("class-list-item", selected === row.id && "active")}>
                  <button onClick={() => setSelected(row.id)} aria-pressed={selected === row.id}>
                    <strong>{row.name}</strong>
                    <code>{row.code}</code>
                    <span>
                      {row.grade} 级 · {row.student_count ?? "—"} 人
                    </span>
                  </button>
                  <button
                    className={cx("favorite", favorite && "active")}
                    aria-pressed={favorite}
                    aria-label={`${favorite ? "取消收藏" : "收藏班级"} ${row.name}`}
                    onClick={() => toggleFavorite(row.id)}
                  >
                    <Star />
                  </button>
                </div>
              );
            })}
          </div>
          <div className="class-schedule">
            {item ? (
              <ClassTimetable
                me={me}
                item={item}
                favorite={favorites.includes(item.id)}
                onFavorite={() => toggleFavorite(item.id)}
              />
            ) : (
              <EmptyState icon={<UsersRound />} title="选择一个行政班" text="选择班级后可查看周课表。" />
            )}
          </div>
        </div>
      )}
    </AcademicPanel>
  );
}
