import { Fragment, useState } from "react";
import {
  ArrowRight,
  Clock3,
  Coffee,
  MapPin,
  UserRound,
  UsersRound,
  CalendarDays,
  GraduationCap,
  StickyNote,
} from "lucide-react";
import { EmptyState, Modal, cssVars, cx, useMediaQuery } from "../../components/UI";
import * as T from "../../lib/time.js";
import { formatTimeRange, formatUnits, formatUnitsWithTime } from "../../lib/courses.js";
import { layoutItems, layoutTimeline, timeBoundaries } from "../../lib/overlap.js";
import type { LessonItem } from "../../types";
import { Classmates } from "./Classmates";

const WEEKDAYS = T.WEEKDAY_LONG;

type GridProps = {
  lessons: LessonItem[];
  monday: Date | null;
  now: Date;
  currentWeek: boolean;
  onSelect: (item: LessonItem) => void;
  onDay: (day: number) => void;
};

export function WeekGrid(props: GridProps) {
  const compact = useMediaQuery("(max-width: 800px)");
  if (!props.lessons.length)
    return <EmptyState icon={<Coffee />} title="本周没有课程" text="可切换其他周查看课程安排。" />;
  return compact ? <CompactWeek {...props} /> : <DesktopWeek {...props} />;
}

export function ScheduleSkeleton() {
  return (
    <div className="schedule-skeleton" aria-label="正在加载课表">
      <div className="skeleton-head" />
      {Array.from({ length: 5 }, (_, index) => (
        <div className="skeleton-row" key={index}>
          <i />
          <span />
          <span />
          <span />
          <span />
          <span />
        </div>
      ))}
    </div>
  );
}

function weekBounds(lessons: LessonItem[]) {
  let lo = 8 * 60;
  let hi = 18 * 60;
  lessons.forEach((item) => {
    lo = Math.min(lo, item.start);
    hi = Math.max(hi, item.end);
  });
  return {
    lo: Math.max(0, Math.floor(lo / 60) * 60 - 20),
    hi: Math.min(23 * 60 + 59, Math.ceil(hi / 60) * 60 + 10),
  };
}

function lessonDetails(item: LessonItem) {
  return {
    room: item.activity.room || item.activity.building || "地点待定",
    teachers: (item.activity.teachers || []).join("、") || "教师待定",
  };
}

function lessonAriaLabel(item: LessonItem, live: boolean) {
  const { room, teachers } = lessonDetails(item);
  return `${live ? "上课中，" : ""}${item.courseName}，${formatUnitsWithTime(item)}，${room}，任课教师：${teachers}`;
}

function LessonContent({ item, compact = false }: { item: LessonItem; compact?: boolean }) {
  const { room, teachers } = lessonDetails(item);
  return (
    <>
      <span className="lesson-accent" />
      {compact ? (
        <span className="lesson-time">
          <span>{T.formatMinutes(item.start)}</span>
          <span>–{T.formatMinutes(item.end)}</span>
        </span>
      ) : (
        <span className="lesson-time">{formatTimeRange(item)}</span>
      )}
      <strong>{item.courseName}</strong>
      <span className="lesson-room">
        <MapPin />
        <span>{room}</span>
      </span>
      <span className="lesson-teacher">
        <UserRound />
        <span>{teachers}</span>
      </span>
    </>
  );
}

function WeekHeaderCells({
  monday,
  now,
  currentWeek,
  onDay,
}: Pick<GridProps, "monday" | "now" | "currentWeek" | "onDay">) {
  const todayColumn = monday ? T.daysBetween(monday, now) : -1;
  return (
    <>
      <div className="week-corner">
        <Clock3 />
      </div>
      {WEEKDAYS.map((name, index) => {
        const date = monday ? T.addDays(monday, index) : null;
        const today = currentWeek && index === todayColumn;
        return (
          <button
            className={cx("week-day", today && "today")}
            key={name}
            onClick={() => onDay(index)}
            aria-current={today ? "date" : undefined}
            aria-label={`查看${name}课程`}
          >
            <span>{name}</span>
            <strong>{date?.getDate() || "·"}</strong>
            {today && <i />}
          </button>
        );
      })}
    </>
  );
}

function weekLayout(lessons: LessonItem[], monday: Date | null, now: Date, currentWeek: boolean) {
  const { lo, hi } = weekBounds(lessons);
  const todayColumn = monday ? T.daysBetween(monday, now) : -1;
  const nowMinute = T.nowMinutes(now);
  const showNow = currentWeek && todayColumn >= 0 && todayColumn <= 6 && nowMinute >= lo && nowMinute <= hi;
  const days = WEEKDAYS.map(
    (_, day) => layoutItems(lessons.filter((item) => item.day === day)) as LessonItem[],
  );
  return { lo, hi, todayColumn, nowMinute, showNow, days };
}

const desktopLayout = { ppm: 1, minHeight: 98, gap: 7 };

function DesktopWeek({ lessons, monday, now, currentWeek, onSelect, onDay }: GridProps) {
  const { lo, hi, todayColumn, nowMinute, showNow, days } = weekLayout(lessons, monday, now, currentWeek);
  const timeline = layoutTimeline(lessons, lo, hi, desktopLayout);
  const height = timeline.height;
  const hourMarks = timeBoundaries([], lo, hi).filter((minute) => minute % 60 === 0);

  return (
    <div className="week-scroll">
      <div className="week-grid" style={{ height: `${height + 56}px` }}>
        <WeekHeaderCells onDay={onDay} monday={monday} now={now} currentWeek={currentWeek} />
        <div className="week-axis" style={{ height }}>
          {hourMarks.map((minute) => (
            <span key={minute} style={{ top: `${timeline.at(minute)}px` }}>
              {T.formatMinutes(minute)}
            </span>
          ))}
        </div>
        {WEEKDAYS.map((_, index) => {
          const today = currentWeek && index === todayColumn;
          const dayLessons = days[index];
          return (
            <div className={cx("week-column", today && "today")} style={{ height }} key={index}>
              {hourMarks.map((minute) => (
                <i className="hour-line" key={minute} style={{ top: `${timeline.at(minute)}px` }} />
              ))}
              {today && showNow && (
                <div className="now-line" style={{ top: `${timeline.at(nowMinute)}px` }}>
                  <span>{T.formatMinutes(nowMinute)}</span>
                </div>
              )}
              {dayLessons.map((item, lessonIndex) => {
                const lanes = item.lanes || 1;
                const live = today && item.start <= nowMinute && nowMinute < item.end;
                const blockHeight = Math.max(
                  desktopLayout.minHeight,
                  timeline.at(item.end) - timeline.at(item.start) - desktopLayout.gap,
                );
                return (
                  <button
                    key={`${item.courseName}-${item.start}-${lessonIndex}`}
                    className={cx("lesson-block", live && "live")}
                    style={cssVars({
                      "--lesson-color": item.color,
                      top: `${timeline.at(item.start) + 2}px`,
                      height: `${blockHeight}px`,
                      left: `calc(${((item.lane || 0) * 100) / lanes}% + 3px)`,
                      width: `calc(${100 / lanes}% - 6px)`,
                    })}
                    onClick={() => onSelect(item)}
                    aria-label={lessonAriaLabel(item, live)}
                  >
                    <LessonContent item={item} />
                    {live && <em>上课中</em>}
                  </button>
                );
              })}
            </div>
          );
        })}
      </div>
    </div>
  );
}

function CompactWeek({ lessons, monday, now, currentWeek, onSelect, onDay }: GridProps) {
  const { lo, hi, todayColumn, nowMinute, showNow, days } = weekLayout(lessons, monday, now, currentWeek);

  const boundaries = timeBoundaries(days.flat(), lo, hi, showNow ? nowMinute : null) as number[];
  const rowOf = new Map(boundaries.map((minute, index) => [minute, index]));
  const segments = boundaries.slice(0, -1).map((start, index) => ({ start, end: boundaries[index + 1] }));
  const hours = new Set(boundaries.filter((minute) => minute % 60 === 0));
  const rows = segments
    .map(({ start, end }) => `minmax(${Math.max(5, (end - start) * 0.62)}px, auto)`)
    .join(" ");
  return (
    <div className="compact-week-grid" style={cssVars({ gridTemplateRows: `48px ${rows}` })}>
      <WeekHeaderCells onDay={onDay} monday={monday} now={now} currentWeek={currentWeek} />
      {segments.map(({ start, end }, segmentIndex) => (
        <Fragment key={start}>
          <div className="compact-axis-cell" style={{ gridColumn: 1, gridRow: segmentIndex + 2 }}>
            {hours.has(start) && <span>{T.formatMinutes(start)}</span>}
            {segmentIndex === segments.length - 1 && hours.has(end) && (
              <span className="axis-end">{T.formatMinutes(end)}</span>
            )}
          </div>
          {WEEKDAYS.map((_, day) => (
            <div
              className={cx(
                "compact-grid-cell",
                hours.has(start) && "hour",
                currentWeek && day === todayColumn && "today",
              )}
              style={{ gridColumn: day + 2, gridRow: segmentIndex + 2 }}
              key={day}
            />
          ))}
        </Fragment>
      ))}
      {days.map((dayLessons, day) =>
        dayLessons.map((item, lessonIndex) => {
          const lanes = item.lanes || 1;
          const live = currentWeek && day === todayColumn && item.start <= nowMinute && nowMinute < item.end;
          const startRow = (rowOf.get(item.start) || 0) + 2;
          const endRow = (rowOf.get(item.end) || boundaries.length - 1) + 2;
          return (
            <button
              key={`${item.courseName}-${item.start}-${lessonIndex}`}
              className={cx("lesson-block compact-lesson-block", live && "live")}
              style={cssVars({
                "--lesson-color": item.color,
                gridColumn: day + 2,
                gridRow: `${startRow} / ${endRow}`,
                width: `calc(${100 / lanes}% - 2px)`,
                marginLeft: `calc(${((item.lane || 0) * 100) / lanes}% + 1px)`,
              })}
              onClick={() => onSelect(item)}
              aria-label={lessonAriaLabel(item, live)}
            >
              <LessonContent item={item} compact />
              {live && <em>上课中</em>}
            </button>
          );
        }),
      )}
      {showNow && (
        <div
          className="compact-now-line"
          style={{ gridColumn: todayColumn + 2, gridRow: (rowOf.get(nowMinute) || 0) + 2 }}
        >
          <span>{T.formatMinutes(nowMinute)}</span>
        </div>
      )}
    </div>
  );
}

export function DayView({
  lessons,
  selectedDay,
  setDay,
  monday,
  now,
  currentWeek,
  onSelect,
}: {
  lessons: LessonItem[];
  selectedDay: number;
  setDay: (day: number) => void;
  monday: Date | null;
  now: Date;
  currentWeek: boolean;
  onSelect: (item: LessonItem) => void;
}) {
  const items = lessons.filter((item) => item.day === selectedDay);
  const date = monday ? T.addDays(monday, selectedDay) : null;
  const isToday = currentWeek && selectedDay === T.dayIndex(now);
  const nextLesson = isToday ? items.find((item) => item.start > T.nowMinutes(now)) : undefined;
  const nowMinute = T.nowMinutes(now);
  return (
    <div className="day-view">
      <div className="day-strip" role="group" aria-label="选择日期">
        {WEEKDAYS.map((name, index) => {
          const dayDate = monday ? T.addDays(monday, index) : null;
          return (
            <button
              aria-pressed={selectedDay === index}
              className={cx(
                selectedDay === index && "selected",
                currentWeek && index === T.dayIndex(now) && "today",
              )}
              key={name}
              onClick={() => setDay(index)}
            >
              <span>{name}</span>
              <strong>{dayDate?.getDate() || "·"}</strong>
              {lessons.some((item) => item.day === index) && <i />}
            </button>
          );
        })}
      </div>
      <div className="day-heading">
        <div>
          <span className="eyebrow">每日安排</span>
          <h3>
            {WEEKDAYS[selectedDay]}
            {date ? ` · ${date.getMonth() + 1} 月 ${date.getDate()} 日` : ""}
          </h3>
        </div>
        <span>{items.length ? `${items.length} 节课程` : "没有课程"}</span>
      </div>
      {items.length ? (
        <ol className="day-lessons">
          {items.map((item, index) => {
            const live = isToday && item.start <= nowMinute && nowMinute < item.end;
            const past = isToday && item.end <= nowMinute;
            const next = item === nextLesson;
            return (
              <li key={`${item.courseName}-${item.start}-${index}`}>
                <button
                  className={cx("day-lesson", live && "live", past && "past")}
                  onClick={() => onSelect(item)}
                  style={cssVars({ "--lesson-color": item.color })}
                >
                  <span className="day-lesson-index">{String(index + 1).padStart(2, "0")}</span>
                  <span className="day-lesson-time">
                    <strong>{T.formatMinutes(item.start)}</strong>
                    <small>{T.formatMinutes(item.end)}</small>
                  </span>
                  <i className="day-lesson-line" />
                  <span className="day-lesson-body">
                    <span className="day-lesson-title">
                      <strong>{item.courseName}</strong>
                      {live && <em>上课中</em>}
                      {next && <em className="next">下一节</em>}
                    </span>
                    <span>
                      <MapPin />
                      {[item.activity.campus, item.activity.room || item.activity.building]
                        .filter(Boolean)
                        .join(" · ") || "地点待定"}
                    </span>
                    <span>
                      <UserRound />
                      {(item.activity.teachers || []).join("、") || "教师待定"}
                      <Clock3 />
                      {formatUnits(item.activity)}
                    </span>
                  </span>
                  <ArrowRight />
                </button>
              </li>
            );
          })}
        </ol>
      ) : (
        <EmptyState
          icon={<Coffee />}
          title={`${WEEKDAYS[selectedDay]}没有课`}
          text={isToday ? "今天没有课程安排，可切换日期查看其他课程。" : "这一天没有课程安排。"}
        />
      )}
    </div>
  );
}

export function LessonDetail({
  item,
  semesterId,
  monday,
  week,
  onClose,
}: {
  item: LessonItem;
  semesterId: number;
  monday: Date | null;
  week: number;
  onClose: () => void;
}) {
  const [showClassmates, setShowClassmates] = useState(false);
  const { lessonId, lessonCode } = item.activity;
  const hasLesson = lessonId != null && Number.isSafeInteger(lessonId) && lessonId > 0;
  const date = monday ? T.addDays(monday, item.day) : null;
  return (
    <Modal title={item.courseName} onClose={onClose} className="lesson-modal">
      <div className="lesson-modal-color" style={{ background: item.color }} />
      {hasLesson ? (
        <div className="segmented" role="group" aria-label="课程信息">
          <button
            className={showClassmates ? "" : "active"}
            aria-pressed={!showClassmates}
            onClick={() => setShowClassmates(false)}
          >
            <CalendarDays />
            课程详情
          </button>
          <button
            className={showClassmates ? "active" : ""}
            aria-pressed={showClassmates}
            onClick={() => setShowClassmates(true)}
          >
            <UsersRound />
            同班同学
          </button>
        </div>
      ) : (
        <span className="eyebrow">课程详情</span>
      )}
      <h2>{item.courseName}</h2>
      <p className="lesson-modal-sub">
        第 {week} 周{date ? ` · ${date.getMonth() + 1} 月 ${date.getDate()} 日 ${WEEKDAYS[item.day]}` : ""}
        {lessonCode && ` · 教学班 ${lessonCode}`}
      </p>
      {hasLesson && <Classmates lessonId={showClassmates ? lessonId : null} semesterId={semesterId} />}
      {!showClassmates && <LessonInfo item={item} />}
    </Modal>
  );
}

function LessonInfo({ item }: { item: LessonItem }) {
  const activity = item.activity;
  const weeks = activity.weeksStr
    ? `${activity.weeksStr} 周`
    : activity.weekIndexes?.length
      ? `第 ${activity.weekIndexes.join("、")} 周`
      : "—";
  return (
    <>
      <div className="lesson-modal-time">
        <Clock3 />
        <div>
          <strong>{formatTimeRange(item)}</strong>
          <span>{formatUnits(activity)}</span>
        </div>
      </div>
      <dl className="detail-list">
        <div>
          <dt>
            <MapPin />
            上课地点
          </dt>
          <dd>{[activity.campus, activity.building, activity.room].filter(Boolean).join(" · ") || "—"}</dd>
        </div>
        <div>
          <dt>
            <UserRound />
            任课教师
          </dt>
          <dd>{(activity.teachers || []).join("、") || "—"}</dd>
        </div>
        {activity.stdCount != null && Number.isSafeInteger(activity.stdCount) && activity.stdCount >= 0 && (
          <div>
            <dt>
              <UsersRound />
              选课人数
            </dt>
            <dd>{activity.stdCount} 人</dd>
          </div>
        )}
        <div>
          <dt>
            <CalendarDays />
            上课周次
          </dt>
          <dd>{weeks}</dd>
        </div>
        <div>
          <dt>
            <GraduationCap />
            课程学分
          </dt>
          <dd>{activity.credits ?? "—"}</dd>
        </div>
        <div>
          <dt>
            <StickyNote />
            排课备注
          </dt>
          <dd>{activity.remark?.trim() || "无"}</dd>
        </div>
      </dl>
    </>
  );
}
