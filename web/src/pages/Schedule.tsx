import { useState } from "react";
import {
  AlertCircle,
  ArrowRight,
  CalendarDays,
  CalendarRange,
  BookOpenText,
  ChevronLeft,
  ChevronRight,
  List,
  RefreshCw,
  RotateCcw,
  X,
} from "lucide-react";
import { EmptyState, Spinner } from "../components/UI";
import * as T from "../lib/time.js";
import type { LessonItem, Me } from "../types";
import { DayView, LessonDetail, ScheduleSkeleton, WeekGrid } from "./schedule/Calendar";
import { SemesterDialog } from "./schedule/SemesterDialog";
import { Overview } from "./schedule/Overview";
import { useSchedule, type ScheduleState } from "./schedule/useSchedule";

type ScheduleProps = { me: Me; onMeChange: (patch: Partial<Me>) => void; onReauth: () => void };

function SyncNotice({
  me,
  onReauth,
  schedule,
}: Pick<ScheduleProps, "me" | "onReauth"> & { schedule: ScheduleState }) {
  const key = `kb_sso_tip_${me.student_id}`;
  const [dismissed, setDismissed] = useState(() => {
    try {
      return localStorage.getItem(key) === "1";
    } catch {
      return false;
    }
  });
  const warning = me.status !== "ok";
  if (!warning && (!me.sso_short || dismissed)) return null;
  const retry = me.status === "error";
  const message = warning
    ? me.last_error || (retry ? "同步失败" : "登录状态异常，请重新登录")
    : `扫码登录有效期较短。本站每 ${me.keepalive?.every_minutes || 20} 分钟尝试保持登录，过期后需要重新登录。`;
  function dismiss() {
    setDismissed(true);
    try {
      localStorage.setItem(key, "1");
    } catch {
      /* optional */
    }
  }
  return (
    <div className={"status-banner " + (!warning ? "info" : retry ? "warn" : "danger")} role="status">
      <AlertCircle />
      <span>{message}</span>
      <button
        onClick={retry ? schedule.refresh : onReauth}
        disabled={retry && (schedule.loading || schedule.refreshing)}
      >
        {retry ? "重试刷新" : warning ? "重新登录" : "改用密码登录"}
        <ArrowRight />
      </button>
      {!warning && (
        <button className="icon-button" aria-label="不再提示" onClick={dismiss}>
          <X />
        </button>
      )}
    </div>
  );
}

function Toolbar({ me, schedule: s }: { me: Me; schedule: ScheduleState }) {
  const [opened, setOpened] = useState(false);
  return (
    <div className="timetable-head">
      <div className="week-navigator">
        <button
          className="icon-button"
          disabled={s.week <= 1 || s.loading}
          onClick={() => s.change({ week: s.week - 1 })}
          aria-label="上一周"
        >
          <ChevronLeft />
        </button>
        <div>
          <h2 aria-live="polite">
            {s.loading ? "加载中…" : `第 ${s.week} 周`}
            {s.currentWeek && <span>本周</span>}
          </h2>
          {s.monday && <p>{T.formatWeekRange(s.monday)}</p>}
        </div>
        <button
          className="icon-button"
          disabled={s.week >= s.maxWeek || s.loading}
          onClick={() => s.change({ week: s.week + 1 })}
          aria-label="下一周"
        >
          <ChevronRight />
        </button>
      </div>
      <div className="timetable-tools">
        <select
          className="select semester-select"
          value={s.semesterId}
          onChange={(e) => s.chooseSemester(Number(e.target.value))}
          aria-label="选择学期"
        >
          {!me.semesters.some((item) => item.id === s.semesterId) && (
            <option value={s.semesterId}>{s.timetable?.semester_name || "所选学期"}</option>
          )}
          {me.semesters.map((item) => (
            <option key={item.id} value={item.id}>
              {item.name}
              {item.id === me.current_semester_id ? " · 当前" : ""}
            </option>
          ))}
        </select>
        <button
          className="button secondary term-open"
          onClick={() => setOpened(true)}
          aria-label="学期总览"
          title="学期课程、校历与教务待办"
        >
          <BookOpenText />
          <span>学期总览</span>
        </button>
        {opened && <SemesterDialog key={s.semesterId} schedule={s} onClose={() => setOpened(false)} />}
        <button className="button secondary today-button" onClick={s.jumpToday} aria-label="回到今天">
          <RotateCcw />
          <span>今天</span>
        </button>
        <div className="segmented" role="group" aria-label="课表视图">
          {(
            [
              ["week", "周视图", CalendarRange],
              ["day", "日视图", List],
            ] as const
          ).map(([id, label, Icon]) => (
            <button
              key={id}
              className={s.view === id ? "active" : ""}
              aria-pressed={s.view === id}
              onClick={() => s.change({ view: id })}
            >
              <Icon />
              {label}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}

function greeting(hour: number) {
  if (hour < 6) return "夜深了";
  if (hour < 11) return "早上好";
  if (hour < 14) return "中午好";
  if (hour < 18) return "下午好";
  return "晚上好";
}

export function Schedule({ me, onMeChange, onReauth }: ScheduleProps) {
  const s = useSchedule(me, onMeChange);
  const [selected, setSelected] = useState<LessonItem | null>(null);
  const { now, lessons, monday, currentWeek, timetable, loading, error, refreshing } = s;
  const grid = { now, lessons, monday, currentWeek, onSelect: setSelected };
  const onDay = (day: number) => s.change({ day, view: "day" });
  const fetched = timetable?.fetched_at || me.last_success_at;
  const date = `${now.getMonth() + 1} 月 ${now.getDate()} 日 · ${T.WEEKDAY_LONG[T.dayIndex(now)]}`;
  function content() {
    if (loading) return <ScheduleSkeleton />;
    if (error)
      return (
        <EmptyState
          icon={<AlertCircle />}
          title="课表暂时加载失败"
          text={error}
          action={
            <button className="button primary" onClick={s.retry}>
              重新加载
            </button>
          }
        />
      );
    if (!timetable)
      return (
        <EmptyState
          icon={<CalendarDays />}
          title="这个学期还没有课表"
          text="从教务系统同步一次，课程就会出现在这里。"
          action={
            <button className="button primary" disabled={refreshing} onClick={s.refresh}>
              <RefreshCw />
              立即同步
            </button>
          }
        />
      );
    if (s.view === "week") return <WeekGrid {...grid} onDay={onDay} />;
    return <DayView {...grid} selectedDay={s.day} setDay={onDay} />;
  }
  return (
    <div className="schedule-page">
      <header className="schedule-heading">
        <div>
          <h1>
            {greeting(now.getHours())}，{me.name || "同学"}
          </h1>
          <p>{date}</p>
        </div>
        <div className="sync-actions">
          <div>
            <span>{fetched ? `${T.relativeTime(fetched)}更新` : "尚未同步"}</span>
            <small>
              {me.refresh_pending
                ? "已排队，等待自动同步"
                : me.next_refresh_at
                  ? `下次同步 ${T.formatDateTime(me.next_refresh_at)}`
                  : "自动同步已暂停"}
            </small>
          </div>
          <button
            className="button primary"
            disabled={refreshing || loading}
            onClick={s.refresh}
            aria-label="同步课表"
          >
            {refreshing ? <Spinner /> : <RefreshCw />}
            <span>{refreshing ? "同步中" : "同步课表"}</span>
          </button>
        </div>
      </header>
      <SyncNotice me={me} onReauth={onReauth} schedule={s} />
      {timetable && <Overview schedule={s} onSelect={setSelected} onDay={onDay} />}
      <section className="timetable-panel" aria-label="课程安排">
        <Toolbar me={me} schedule={s} />
        {content()}
      </section>
      <p className="keyboard-hint">
        <kbd>←</kbd>
        <kbd>→</kbd>切换{s.view === "week" ? "周次" : "日期"} <kbd>T</kbd>回到今天 <kbd>W</kbd> / <kbd>D</kbd>
        切换视图
      </p>
      {selected && (
        <LessonDetail
          key={`${me.student_id}:${s.semesterId}:${selected.activity.lessonId}`}
          item={selected}
          semesterId={s.semesterId}
          monday={monday}
          week={s.week}
          onClose={() => setSelected(null)}
        />
      )}
    </div>
  );
}
