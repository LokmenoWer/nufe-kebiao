import { useState, type ReactNode } from "react";
import { formatUnits } from "../../lib/courses.js";
import { WEEKDAY_LONG } from "../../lib/time.js";
import type { ApiResource } from "../../lib/useApiResource";
import type { Activity } from "../../types";
import { Refresh, ResourceView } from "./resource";

export interface ScheduleData {
  current_week?: number | null;
  week_indices?: number[];
  activities: Activity[];
}

function scheduleWeeks(data: ScheduleData) {
  const weeks = new Set((data.week_indices ?? []).map(Number));
  for (const row of data.activities) {
    for (const week of row.weekIndexes) weeks.add(week);
  }
  if (data.current_week) weeks.add(Number(data.current_week));
  return [...weeks].filter((x) => Number.isInteger(x) && x > 0 && x <= 60).sort((a, b) => a - b);
}

export function WeeklyTimetable({
  resource,
  children,
  mobileFallback,
}: {
  resource: ApiResource<ScheduleData>;
  children?: ReactNode;
  mobileFallback?: string;
}) {
  const [chosenWeek, setChosenWeek] = useState<number | null>(null);
  const { data } = resource;
  const weeks = data ? scheduleWeeks(data) : [];
  const preferredWeek = chosenWeek ?? Number(data?.current_week);
  const week = weeks.includes(preferredWeek) ? preferredWeek : weeks[0];
  const activities = data?.activities.filter((x) => x.weekIndexes.includes(week)) ?? [];
  return (
    <>
      <div className="academic-toolbar">
        {children}
        {weeks.length > 0 && (
          <select
            className="select"
            value={week}
            onChange={(e) => setChosenWeek(Number(e.target.value))}
            aria-label="选择周次"
          >
            {weeks.map((x) => (
              <option key={x} value={x}>
                第 {x} 周
              </option>
            ))}
          </select>
        )}
        <Refresh resource={resource} />
      </div>
      <ResourceView resource={resource} mobileFallback={mobileFallback}>
        {(table) =>
          table.activities.length ? (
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
                            {formatUnits(item)}
                            {item.startTime && item.endTime && (
                              <small>
                                {item.startTime}–{item.endTime}
                              </small>
                            )}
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
          ) : (
            <p className="muted-text" role="status">
              该学期暂无排课记录。
            </p>
          )
        }
      </ResourceView>
    </>
  );
}
