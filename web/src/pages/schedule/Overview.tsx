import { ArrowUpRight, Clock3, Coffee, MapPin, UserRound } from "lucide-react";
import type { LessonItem } from "../../types";
import { formatTimeRange } from "../../lib/courses.js";
import { dayIndex, nowMinutes, WEEKDAY_LONG, WEEKDAY_SHORT } from "../../lib/time.js";
import type { ScheduleState } from "./useSchedule";

type Props = {
  schedule: ScheduleState;
  onSelect: (lesson: LessonItem) => void;
  onDay: (day: number) => void;
};

export function Overview({ schedule, onSelect, onDay }: Props) {
  const { week, lessons, now, currentWeek } = schedule;
  const today = dayIndex(now);
  const minutes = nowMinutes(now);
  const todayLessons = lessons.filter((item) => item.day === today);
  const live = currentWeek && todayLessons.find((item) => item.start <= minutes && minutes < item.end);
  const focus = currentWeek ? live || todayLessons.find((item) => item.start > minutes) : lessons[0];
  const counts = WEEKDAY_LONG.map((_, day) => lessons.filter((item) => item.day === day).length);
  const totalMinutes = lessons.reduce((sum, item) => sum + item.end - item.start, 0);
  const period = currentWeek ? "本周" : `第 ${week} 周`;
  const wait = focus && currentWeek ? focus.start - minutes : 0;
  const label = !currentWeek
    ? `${period}首节课 · ${WEEKDAY_LONG[focus?.day ?? 0]}`
    : live
      ? "正在上课"
      : `下一节课 · ${wait < 60 ? wait + " 分钟后" : "今天"}`;

  return (
    <section className="overview-grid" aria-label="课程概览">
      {focus ? (
        <button
          className="focus-card"
          onClick={() => onSelect(focus)}
          aria-label={`${label}，${focus.courseName}，查看课程详情`}
        >
          <span className="focus-label">
            <i />
            {label}
          </span>
          <strong className="focus-title">
            {focus.courseName}
            <ArrowUpRight />
          </strong>
          <span className="focus-meta">
            <span>
              <Clock3 />
              {formatTimeRange(focus)}
            </span>
            <span>
              <MapPin />
              {[focus.activity.campus, focus.activity.room || focus.activity.building]
                .filter(Boolean)
                .join(" · ") || "地点待定"}
            </span>
            <span>
              <UserRound />
              {(focus.activity.teachers || []).join("、") || "教师待定"}
            </span>
          </span>
          {live && (
            <span className="focus-progress">
              <i style={{ width: `${(100 * (minutes - live.start)) / (live.end - live.start)}%` }} />
            </span>
          )}
        </button>
      ) : (
        <div className="focus-card">
          <span className="focus-label">
            <Coffee />
            {currentWeek ? "今日安排" : period}
          </span>
          <strong className="focus-title">
            {!currentWeek ? "本周没有课程" : todayLessons.length ? "今天的课都上完了" : "今天没有课"}
          </strong>
          <span className="focus-meta">
            {currentWeek ? `今天共 ${todayLessons.length} 节课` : "可切换周次查看其他课程"}
          </span>
        </div>
      )}
      <article className="week-summary">
        <div>
          <h2>{period}课程</h2>
          <strong>
            {lessons.length}
            <small>节</small>
          </strong>
          <p>
            {currentWeek ? `今天 ${todayLessons.length} 节` : `${counts.filter(Boolean).length} 天有课`} · 共{" "}
            {Math.round(totalMinutes / 6) / 10} 小时
          </p>
        </div>
        <div className="load-chart" role="group" aria-label="每天的课程数量">
          {counts.map((count, index) => (
            <button
              key={index}
              className={currentWeek && index === today ? "today" : ""}
              title={`${WEEKDAY_LONG[index]} ${count} 节课`}
              aria-label={`${WEEKDAY_LONG[index]} ${count} 节，查看日程`}
              onClick={() => onDay(index)}
            >
              <span>
                <i style={{ height: `${(count * 100) / Math.max(...counts, 1)}%` }} />
              </span>
              {WEEKDAY_SHORT[index]}
            </button>
          ))}
        </div>
      </article>
    </section>
  );
}
