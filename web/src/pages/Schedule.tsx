import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AlertCircle, ArrowRight, BookOpen, CalendarCheck, CalendarDays, Check, ChevronLeft, ChevronRight, Clock3, Coffee, GraduationCap, MapPin, RefreshCw, RotateCcw, Sparkles, StickyNote, UserRound, X } from "lucide-react";
import { api, withQuery } from "../api";
import { useFeedback } from "../components/Feedback";
import { EmptyState, Modal, PageHeading, Spinner, cssVars, cx, useMediaQuery } from "../components/UI";
import { LiquidGlass } from "../components/LiquidGlass";
import * as T from "../lib/time.js";
import { buildHash, parseHash } from "../lib/hash.js";
import { formatTimeRange, formatUnits, formatUnitsWithTime, lessonsOfWeek, maxWeekOf } from "../lib/courses.js";
import { layoutItems, layoutTimeline, timeBoundaries } from "../lib/overlap.js";
import type { LessonItem, Me, Timetable, ViewMode } from "../types";

const WEEKDAYS = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"];
const STATUS: Record<string, { label: string; tone: string }> = {
  ok: { label: "同步正常", tone: "ok" }, error: { label: "刷新失败", tone: "warn" },
  captcha: { label: "等待验证码", tone: "warn" }, needs_rebind: { label: "需要重新登录", tone: "danger" },
};

function storedView(): ViewMode {
  try { return localStorage.getItem("kb_view") === "day" ? "day" : "week"; } catch { return "week"; }
}
function storedSemester() {
  try { const id = Number(localStorage.getItem("kb_sem")); return Number.isInteger(id) && id > 0 ? id : null; } catch { return null; }
}

export function Schedule({ me, onMeChange, onReauth }: { me: Me; onMeChange: (me: Me) => void; onReauth: () => void }) {
  const initialHash = useRef<any>(parseHash(location.hash));
  const [semesterId, setSemesterId] = useState<number>(() => initialHash.current.semesterId || storedSemester() || me.current_semester_id);
  const [timetable, setTimetable] = useState<Timetable | null>(null);
  const [view, setView] = useState<ViewMode>(initialHash.current.view || storedView());
  const [week, setWeek] = useState<number>(initialHash.current.week || 1);
  const [day, setDay] = useState<number>(initialHash.current.day ?? T.dayIndex(new Date()));
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState("");
  const [selected, setSelected] = useState<LessonItem | null>(null);
  const [now, setNow] = useState(new Date());
  const [ssoDismissed, setSsoDismissed] = useState(() => {
    try { return localStorage.getItem(`kb_sso_tip_${me.student_id}`) === "1"; } catch { return false; }
  });
  const requestId = useRef(0);
  const initialized = useRef(false);
  const { toast } = useFeedback();
  const compact = useMediaQuery("(max-width: 800px)");

  const currentWeek = timetable?.week1_monday && timetable.semester_id === me.current_semester_id ? T.weekOf(now, timetable.week1_monday) : null;
  const maxWeek = maxWeekOf(timetable);
  const lessons = useMemo(() => timetable ? lessonsOfWeek(timetable, week) as LessonItem[] : [], [timetable, week]);
  const monday = timetable?.week1_monday ? T.weekStart(timetable.week1_monday, week) : null;

  useEffect(() => {
    const timer = window.setInterval(() => setNow(new Date()), 60_000);
    return () => window.clearInterval(timer);
  }, []);

  const load = useCallback(async (initial = false) => {
    const id = ++requestId.current;
    setLoading(true); setError("");
    try {
      const data = await api.get<Timetable>(withQuery("api/timetable", { semester_id: semesterId }));
      if (id !== requestId.current) return;
      setTimetable(data);
      try { localStorage.setItem("kb_sem", String(data.semester_id)); } catch { /* optional */ }
      const actualCurrent = data.week1_monday && data.semester_id === me.current_semester_id ? T.weekOf(new Date(), data.week1_monday) : null;
      if (initial && !initialHash.current.week) setWeek(T.clamp(actualCurrent || 1, 1, maxWeekOf(data)));
      else setWeek((value) => T.clamp(value, 1, maxWeekOf(data)));
    } catch (err) {
      if (id !== requestId.current) return;
      if ((err as any).status === 404) setTimetable(null);
      else setError((err as Error).message);
    } finally { if (id === requestId.current) setLoading(false); }
  }, [semesterId, me.current_semester_id]);

  useEffect(() => { void load(!initialized.current); initialized.current = true; }, [load]);

  useEffect(() => {
    document.title = timetable ? `第 ${week} 周 · 南财课表` : "南财课表";
    const hash = buildHash({ semesterId, week, day, view });
    history.replaceState(null, "", `${location.pathname}${location.search}${hash}`);
    try { localStorage.setItem("kb_view", view); } catch { /* optional */ }
  }, [semesterId, week, day, view]);

  const jumpToday = useCallback(() => {
    if (semesterId !== me.current_semester_id) { setSemesterId(me.current_semester_id); return; }
    if (!currentWeek) return toast("该学期尚未配置校历，暂无法定位本周", "info");
    setWeek(T.clamp(currentWeek, 1, maxWeek));
    setDay(T.dayIndex(new Date()));
  }, [semesterId, me.current_semester_id, currentWeek, maxWeek, toast]);

  useEffect(() => {
    const keydown = (event: KeyboardEvent) => {
      if (event.metaKey || event.ctrlKey || event.altKey || /INPUT|TEXTAREA|SELECT/.test((event.target as HTMLElement).tagName) || document.querySelector('[role="dialog"]')) return;
      if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
        event.preventDefault();
        const step = event.key === "ArrowRight" ? 1 : -1;
        if (view === "week") setWeek((value) => T.clamp(value + step, 1, maxWeek));
        else {
          const next = day + step;
          if (next >= 0 && next <= 6) setDay(next);
          else if (week + step >= 1 && week + step <= maxWeek) { setWeek(week + step); setDay(step > 0 ? 0 : 6); }
        }
      } else if (event.key.toLowerCase() === "t") jumpToday();
      else if (event.key.toLowerCase() === "w") setView("week");
      else if (event.key.toLowerCase() === "d") setView("day");
    };
    document.addEventListener("keydown", keydown);
    return () => document.removeEventListener("keydown", keydown);
  }, [view, day, week, maxWeek, jumpToday]);

  const refresh = async () => {
    if (refreshing) return;
    setRefreshing(true);
    try {
      const result = await api.post<any>("api/refresh", { semester_id: semesterId });
      if (result.account) onMeChange({ ...me, ...result.account });
      if (result.timetable) setTimetable(result.timetable);
      if (result.ok === false) toast(result.message || "刷新失败，请稍后重试", "error");
      else toast(result.cached ? "课表已经是最新的" : "课表已更新", "success");
    } catch (err) { toast((err as Error).message, "error"); }
    finally { setRefreshing(false); }
  };

  const todayIndex = T.dayIndex(now);
  const isCurrentWeek = currentWeek === week;
  const todayLessons = lessons.filter((item) => item.day === todayIndex);
  const nowMinutes = T.nowMinutes(now);
  const live = isCurrentWeek ? todayLessons.find((item) => item.start <= nowMinutes && nowMinutes < item.end) : null;
  const next = isCurrentWeek ? todayLessons.find((item) => item.start > nowMinutes) : null;
  const focus = live || next;
  const weekMinutes = lessons.reduce((sum, item) => sum + item.end - item.start, 0);
  const activeDays = new Set(lessons.map((item) => item.day)).size;
  const hour = now.getHours();
  const greeting = hour < 6 ? "夜深了" : hour < 11 ? "早上好" : hour < 14 ? "中午好" : hour < 18 ? "下午好" : "晚上好";

  const banner = me.status !== "ok" ? {
    tone: me.status === "needs_rebind" ? "danger" : "warn",
    text: me.last_error || STATUS[me.status]?.label || "同步状态异常",
    action: me.status === "error" ? "重试刷新" : "重新登录",
  } : me.sso_short && !ssoDismissed ? {
    tone: "info", text: `扫码登录的有效期较短。本站每 ${me.keepalive?.every_minutes || 20} 分钟尝试保持登录，但仍可能需要重新登录；使用账号密码登录更稳定。`, action: "改用密码登录",
  } : null;

  return <div className="schedule-page">
    <PageHeading eyebrow={`${now.getFullYear()} · ${String(now.getMonth() + 1).padStart(2, "0")} · ${String(now.getDate()).padStart(2, "0")} / ${WEEKDAYS[todayIndex]}`} title={`${greeting}，${me.name || "同学"}`} description="查看今天和本周的课程、时间与地点。" actions={<button className="button secondary refresh-button" onClick={refresh} disabled={refreshing || loading}>{refreshing ? <Spinner /> : <RefreshCw />}<span>{refreshing ? "同步中" : "同步课表"}</span></button>} />

    {banner && <div className={`status-banner ${banner.tone}`}><AlertCircle /><span>{banner.text}</span><button onClick={me.status === "error" ? refresh : onReauth}>{banner.action}<ArrowRight /></button>{me.sso_short && me.status === "ok" && <button className="icon-button" aria-label="不再提示" onClick={() => { setSsoDismissed(true); try { localStorage.setItem(`kb_sso_tip_${me.student_id}`, "1"); } catch { /* optional */ } }}><X /></button>}</div>}

    <section className="overview-grid">
      <article className="focus-card">
        <div className="focus-card-top"><span className="focus-label"><i />{live ? "正在上课" : next ? "下一节课" : "今日课程"}</span><span>{isCurrentWeek ? "今天" : `第 ${week} 周`}</span></div>
        {focus ? <div className="focus-content"><div><span className="focus-time">{T.formatMinutes(focus.start)}<small>{T.formatMinutes(focus.end)}</small></span><h2>{focus.courseName}</h2><p><MapPin />{[focus.activity.campus, focus.activity.room || focus.activity.building].filter(Boolean).join(" · ") || "地点待定"}<span>·</span><UserRound />{(focus.activity.teachers || []).join("、") || "教师待定"}</p></div><LiquidGlass className="focus-glass-action" radius={999}><button className="round-arrow" onClick={() => setSelected(focus)} aria-label="查看课程详情"><ArrowRight /></button></LiquidGlass></div> : <div className="focus-content no-class"><div><span className="focus-time">课程安排</span><h2>{isCurrentWeek ? todayLessons.length ? "今天的课程已结束" : "今天没有课程" : "本周没有待上的课"}</h2><p><Coffee />可切换周次或日期查看其他安排。</p></div><Sparkles className="focus-spark" /></div>}
        <div className="focus-progress"><span style={{ width: live ? `${Math.min(100, Math.max(0, (nowMinutes - live.start) / (live.end - live.start) * 100))}%` : "0%" }} /></div>
      </article>
      <div className="stat-stack">
        <article className="stat-card"><span className="stat-icon mint"><CalendarCheck /></span><div><small>今日课程</small><strong>{isCurrentWeek ? todayLessons.length : "—"}<em>节</em></strong></div><span className="stat-caption">{isCurrentWeek ? todayLessons.length ? "点击课程查看详情" : "今天没有课程" : "切换到本周查看"}</span></article>
        <article className="stat-card"><span className="stat-icon lilac"><BookOpen /></span><div><small>本周课程</small><strong>{lessons.length}<em>节</em></strong></div><span className="stat-caption">{activeDays} 天有课 · {Math.round(weekMinutes / 60 * 10) / 10} 小时</span></article>
      </div>
      <article className="sync-card"><div className="sync-card-head"><span className={`status-dot ${me.status}`} /><span>{STATUS[me.status]?.label || "同步状态"}</span><Check /></div><strong>{T.relativeTime(timetable?.fetched_at || me.last_success_at)}更新</strong><p>{me.next_refresh_at ? `下次自动同步 ${T.formatDateTime(me.next_refresh_at)}` : "自动同步已暂停"}</p><div className="sync-line"><i /><i /><i /><i /><i /><i /><i /></div></article>
    </section>

    <section className="timetable-panel">
      <div className="timetable-head">
        <div className="week-navigator"><button className="icon-button" disabled={week <= 1 || loading} onClick={() => setWeek(week - 1)} aria-label="上一周"><ChevronLeft /></button><div><h2>第 {week} 周 {isCurrentWeek && <span>本周</span>}</h2><p>{monday ? T.formatWeekRange(monday) : "暂时无法显示日期"}</p></div><button className="icon-button" disabled={week >= maxWeek || loading} onClick={() => setWeek(week + 1)} aria-label="下一周"><ChevronRight /></button></div>
        <div className="timetable-tools"><select className="select semester-select" value={semesterId} onChange={(e) => { setSemesterId(Number(e.target.value)); setWeek(1); }} aria-label="选择学期">{me.semesters.map((item) => <option key={item.id} value={item.id}>{item.name}{item.id === me.current_semester_id ? " · 当前" : ""}</option>)}</select><button className="button tertiary today-button" onClick={jumpToday} aria-label="回到今天"><RotateCcw /><span>今天</span></button><div className="segmented"><button className={view === "week" ? "active" : ""} onClick={() => setView("week")}>周视图</button><button className={view === "day" ? "active" : ""} onClick={() => setView("day")}>日视图</button></div></div>
      </div>
      <div className="timetable-meta"><span><i className="legend-dot" />{compact && view === "week" ? "查看整周课程与上课详情" : "点击课程查看详情"}</span><span>{timetable?.semester_name || "课表"} · {T.relativeTime(timetable?.fetched_at)}更新</span></div>
      {loading ? <ScheduleSkeleton /> : error ? <EmptyState icon={<AlertCircle />} title="课表暂时加载失败" text={error} action={<button className="button primary" onClick={() => load()}>重新加载</button>} /> : !timetable ? <EmptyState icon={<CalendarDays />} title="这个学期还没有课表" text="从教务系统同步一次，课程就会出现在这里。" action={<button className="button primary" onClick={refresh}><RefreshCw /> 立即同步</button>} /> : view === "week" ? compact ? <CompactWeekGrid lessons={lessons} monday={monday} now={now} currentWeek={isCurrentWeek} onSelect={setSelected} /> : <WeekGrid lessons={lessons} monday={monday} now={now} currentWeek={isCurrentWeek} onSelect={setSelected} /> : <DayView lessons={lessons} selectedDay={day} setDay={setDay} monday={monday} now={now} currentWeek={isCurrentWeek} onSelect={setSelected} />}
    </section>
    <p className="keyboard-hint"><span>←</span><span>→</span> 切换{view === "week" ? "周次" : "日期"} <span>T</span> 回到今天 <span>W</span> / <span>D</span> 切换视图</p>
    {selected && <LessonDetail item={selected} monday={monday} week={week} onClose={() => setSelected(null)} />}
  </div>;
}

function ScheduleSkeleton() {
  return <div className="schedule-skeleton" aria-label="正在加载课表"><div className="skeleton-head" />{Array.from({ length: 5 }, (_, index) => <div className="skeleton-row" key={index}><i /><span /><span /><span /><span /><span /></div>)}</div>;
}

function weekBounds(lessons: LessonItem[]) {
  let lo = 8 * 60;
  let hi = 18 * 60;
  lessons.forEach((item) => { lo = Math.min(lo, item.start); hi = Math.max(hi, item.end); });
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

function lessonAriaLabel(item: LessonItem) {
  const { room, teachers } = lessonDetails(item);
  return `${item.courseName}，${formatUnitsWithTime(item)}，${room}，任课教师：${teachers}`;
}

function LessonContent({ item, compact = false }: { item: LessonItem; compact?: boolean }) {
  const { room, teachers } = lessonDetails(item);
  return <>
    <span className="lesson-accent" />
    {compact ? <span className="lesson-time"><span>{T.formatMinutes(item.start)}</span><span>–{T.formatMinutes(item.end)}</span></span> : <span className="lesson-time">{formatTimeRange(item)}</span>}
    <strong>{item.courseName}</strong>
    <span className="lesson-room"><MapPin /><span>{room}</span></span>
    <span className="lesson-teacher"><UserRound /><span>{teachers}</span></span>
  </>;
}

function WeekHeaderCells({ monday, now, currentWeek }: { monday: Date | null; now: Date; currentWeek: boolean }) {
  const todayColumn = monday ? T.daysBetween(monday, now) : -1;
  return <>
    <div className="week-corner"><Clock3 /></div>
    {WEEKDAYS.map((name, index) => {
      const date = monday ? T.addDays(monday, index) : null;
      const today = currentWeek && index === todayColumn;
      return <div className={cx("week-day", today && "today")} key={name}><span>{name}</span><strong>{date?.getDate() || "·"}</strong>{today && <i />}</div>;
    })}
  </>;
}

function WeekGrid({ lessons, monday, now, currentWeek, onSelect }: { lessons: LessonItem[]; monday: Date | null; now: Date; currentWeek: boolean; onSelect: (item: LessonItem) => void }) {
  if (!lessons.length) return <EmptyState icon={<Coffee />} title="本周没有课程" text="可切换其他周查看课程安排。" />;
  const { lo, hi } = weekBounds(lessons);
  const timeline = layoutTimeline(lessons, lo, hi, { ppm: 0.88, minHeight: 38 });
  const height = timeline.height;
  const hourMarks = Array.from({ length: Math.floor((hi - lo) / 60) + 1 }, (_, index) => Math.ceil(lo / 60) * 60 + index * 60);
  const todayColumn = monday ? T.daysBetween(monday, now) : -1;
  const nowMinute = T.nowMinutes(now);
  const showNow = currentWeek && todayColumn >= 0 && todayColumn <= 6 && nowMinute >= lo && nowMinute <= hi;
  return <div className="week-scroll"><div className="week-grid" style={{ height: `${height + 72}px` }}>
    <WeekHeaderCells monday={monday} now={now} currentWeek={currentWeek} />
    <div className="week-axis" style={{ height }}>{hourMarks.map((minute) => <span key={minute} style={{ top: `${timeline.at(minute)}px` }}>{T.formatMinutes(minute)}</span>)}</div>
    {WEEKDAYS.map((_, index) => {
      const today = currentWeek && index === todayColumn;
      const dayLessons = layoutItems(lessons.filter((item) => item.day === index)) as LessonItem[];
      return <div className={cx("week-column", today && "today")} style={{ height }} key={index}>
        {hourMarks.map((minute) => <i className="hour-line" key={minute} style={{ top: `${timeline.at(minute)}px` }} />)}
        {today && showNow && <div className="now-line" style={{ top: `${timeline.at(nowMinute)}px` }}><span>{T.formatMinutes(nowMinute)}</span></div>}
        {dayLessons.map((item, lessonIndex) => {
          const lanes = item.lanes || 1;
          const live = today && item.start <= nowMinute && nowMinute < item.end;
          const blockHeight = Math.max(38, timeline.at(item.end) - timeline.at(item.start) - 5);
          return <button key={`${item.courseName}-${item.start}-${lessonIndex}`} className={cx("lesson-block", live && "live", blockHeight < 68 && "compact")} style={cssVars({ "--lesson-color": item.color, top: `${timeline.at(item.start) + 2}px`, height: `${blockHeight}px`, left: `calc(${(item.lane || 0) * 100 / lanes}% + 3px)`, width: `calc(${100 / lanes}% - 6px)` })} onClick={() => onSelect(item)} aria-label={lessonAriaLabel(item)}>
            <LessonContent item={item} />{live && <em>上课中</em>}
          </button>;
        })}
      </div>;
    })}
  </div></div>;
}

function CompactWeekGrid({ lessons, monday, now, currentWeek, onSelect }: { lessons: LessonItem[]; monday: Date | null; now: Date; currentWeek: boolean; onSelect: (item: LessonItem) => void }) {
  if (!lessons.length) return <EmptyState icon={<Coffee />} title="本周没有课程" text="可切换其他周查看课程安排。" />;
  const { lo, hi } = weekBounds(lessons);
  const todayColumn = monday ? T.daysBetween(monday, now) : -1;
  const nowMinute = T.nowMinutes(now);
  const showNow = currentWeek && todayColumn >= 0 && todayColumn <= 6 && nowMinute >= lo && nowMinute <= hi;
  const days = WEEKDAYS.map((_, day) => layoutItems(lessons.filter((item) => item.day === day)) as LessonItem[]);
  const boundaries = timeBoundaries(days.flat(), lo, hi, showNow ? nowMinute : null) as number[];
  const rowOf = new Map(boundaries.map((minute, index) => [minute, index]));
  const segments = boundaries.slice(0, -1).map((start, index) => ({ start, end: boundaries[index + 1] }));
  const hours = new Set(boundaries.filter((minute) => minute % 60 === 0));
  const rows = segments.map(({ start, end }) => `minmax(${Math.max(5, (end - start) * 0.62)}px, auto)`).join(" ");
  return <div className="compact-week-grid" style={cssVars({ gridTemplateRows: `48px ${rows}` })}>
    <WeekHeaderCells monday={monday} now={now} currentWeek={currentWeek} />
    {segments.map(({ start, end }, segmentIndex) => <Fragment key={start}>
      <div className="compact-axis-cell" style={{ gridColumn: 1, gridRow: segmentIndex + 2 }}>
        {hours.has(start) && <span>{T.formatMinutes(start)}</span>}
        {segmentIndex === segments.length - 1 && hours.has(end) && <span className="axis-end">{T.formatMinutes(end)}</span>}
      </div>
      {WEEKDAYS.map((_, day) => <div className={cx("compact-grid-cell", hours.has(start) && "hour", currentWeek && day === todayColumn && "today")} style={{ gridColumn: day + 2, gridRow: segmentIndex + 2 }} key={day} />)}
    </Fragment>)}
    {days.map((dayLessons, day) => dayLessons.map((item, lessonIndex) => {
      const lanes = item.lanes || 1;
      const live = currentWeek && day === todayColumn && item.start <= nowMinute && nowMinute < item.end;
      const startRow = (rowOf.get(item.start) || 0) + 2;
      const endRow = (rowOf.get(item.end) || boundaries.length - 1) + 2;
      return <button key={`${item.courseName}-${item.start}-${lessonIndex}`} className={cx("lesson-block compact-lesson-block", live && "live")} style={cssVars({ "--lesson-color": item.color, gridColumn: day + 2, gridRow: `${startRow} / ${endRow}`, width: `calc(${100 / lanes}% - 2px)`, marginLeft: `calc(${(item.lane || 0) * 100 / lanes}% + 1px)` })} onClick={() => onSelect(item)} aria-label={lessonAriaLabel(item)}>
        <LessonContent item={item} compact />{live && <em>上课中</em>}
      </button>;
    }))}
    {showNow && <div className="compact-now-line" style={{ gridColumn: todayColumn + 2, gridRow: (rowOf.get(nowMinute) || 0) + 2 }}><span>{T.formatMinutes(nowMinute)}</span></div>}
  </div>;
}

function DayView({ lessons, selectedDay, setDay, monday, now, currentWeek, onSelect }: { lessons: LessonItem[]; selectedDay: number; setDay: (day: number) => void; monday: Date | null; now: Date; currentWeek: boolean; onSelect: (item: LessonItem) => void }) {
  const items = lessons.filter((item) => item.day === selectedDay);
  const date = monday ? T.addDays(monday, selectedDay) : null;
  const isToday = currentWeek && selectedDay === T.dayIndex(now);
  const nowMinute = T.nowMinutes(now);
  return <div className="day-view">
    <div className="day-strip" role="tablist" aria-label="选择日期">{WEEKDAYS.map((name, index) => {
      const dayDate = monday ? T.addDays(monday, index) : null;
      return <button role="tab" aria-selected={selectedDay === index} className={cx(selectedDay === index && "selected", currentWeek && index === T.dayIndex(now) && "today")} key={name} onClick={() => setDay(index)}><span>{name}</span><strong>{dayDate?.getDate() || "·"}</strong>{lessons.some((item) => item.day === index) && <i />}</button>;
    })}</div>
    <div className="day-heading"><div><span className="eyebrow">每日安排</span><h3>{WEEKDAYS[selectedDay]}{date ? ` · ${date.getMonth() + 1} 月 ${date.getDate()} 日` : ""}</h3></div><span>{items.length ? `${items.length} 节课程` : "没有课程"}</span></div>
    {items.length ? <ol className="day-lessons">{items.map((item, index) => {
      const live = isToday && item.start <= nowMinute && nowMinute < item.end;
      const past = isToday && item.end <= nowMinute;
      const next = isToday && !live && item.start > nowMinute && !items.some((other) => other.start > nowMinute && other.start < item.start);
      return <li key={`${item.courseName}-${item.start}`}><button className={cx("day-lesson", live && "live", past && "past")} onClick={() => onSelect(item)} style={cssVars({ "--lesson-color": item.color })}><span className="day-lesson-index">{String(index + 1).padStart(2, "0")}</span><span className="day-lesson-time"><strong>{T.formatMinutes(item.start)}</strong><small>{T.formatMinutes(item.end)}</small></span><i className="day-lesson-line" /><span className="day-lesson-body"><span className="day-lesson-title"><strong>{item.courseName}</strong>{live && <em>上课中</em>}{next && <em className="next">下一节</em>}</span><span><MapPin />{[item.activity.campus, item.activity.room || item.activity.building].filter(Boolean).join(" · ") || "地点待定"}</span><span><UserRound />{(item.activity.teachers || []).join("、") || "教师待定"}<Clock3 />{formatUnits(item.activity)}</span></span><ArrowRight /></button></li>;
    })}</ol> : <EmptyState icon={<Coffee />} title={`${WEEKDAYS[selectedDay]}没有课`} text={isToday ? "今天没有课程安排，可切换日期查看其他课程。" : "这一天没有课程安排。"} />}
  </div>;
}

function LessonDetail({ item, monday, week, onClose }: { item: LessonItem; monday: Date | null; week: number; onClose: () => void }) {
  const activity = item.activity;
  const date = monday ? T.addDays(monday, item.day) : null;
  const weeks = activity.weeksStr ? `${activity.weeksStr} 周` : activity.weekIndexes?.length ? `第 ${activity.weekIndexes.join("、")} 周` : "—";
  return <Modal title={item.courseName} onClose={onClose} className="lesson-modal"><div className="lesson-modal-color" style={{ background: item.color }} /><span className="eyebrow">课程详情</span><h2>{item.courseName}</h2><p className="lesson-modal-sub">第 {week} 周{date ? ` · ${date.getMonth() + 1} 月 ${date.getDate()} 日 ${WEEKDAYS[item.day]}` : ""}</p><div className="lesson-modal-time"><Clock3 /><div><strong>{formatTimeRange(item)}</strong><span>{formatUnits(activity)}</span></div></div><dl className="detail-list"><div><dt><MapPin />上课地点</dt><dd>{[activity.campus, activity.building, activity.room].filter(Boolean).join(" · ") || "—"}</dd></div><div><dt><UserRound />任课教师</dt><dd>{(activity.teachers || []).join("、") || "—"}</dd></div><div><dt><CalendarDays />上课周次</dt><dd>{weeks}</dd></div><div><dt><GraduationCap />课程学分</dt><dd>{activity.credits ?? "—"}</dd></div><div><dt><StickyNote />排课备注</dt><dd>{activity.remark?.trim() || "无"}</dd></div></dl></Modal>;
}
