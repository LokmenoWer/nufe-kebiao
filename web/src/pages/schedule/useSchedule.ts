import { useCallback, useEffect, useMemo, useState } from "react";
import { api, ApiError, errorMessage, withQuery } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { lessonsOfWeek, maxWeekOf } from "../../lib/courses.js";
import { buildHash, parseHash } from "../../lib/hash.js";
import * as T from "../../lib/time.js";
import type { LessonItem, Me, Timetable, ViewMode } from "../../types";

type Position = { semesterId: number; week?: number; view: ViewMode; day: number };
type Snapshot = {
  timetable?: Timetable | null;
  account?: Partial<Me>;
  ok: boolean;
  message?: string;
  cached?: boolean;
};
type ScheduleData = { semesterId: number; loading: boolean; timetable?: Timetable; error?: string };

// 只记住校历公布的总周数，以便刷新后仍能跳到期末没有课的周。
function savedWeekCount(id: number) {
  try {
    const weeks = Number(sessionStorage.getItem(`kb_term_weeks_${id}`));
    if (Number.isInteger(weeks) && weeks > 0 && weeks <= 60) return weeks;
  } catch {
    /* Storage is optional. */
  }
  return 0;
}

async function fetchTimetable(semesterId: number, signal: AbortSignal) {
  const response = await api.get<Timetable>(withQuery("api/timetable", { semester_id: semesterId }), {
    signal,
  });
  if (!response || response.semester_id !== semesterId || !Array.isArray(response.activities))
    throw new Error("课表数据异常，请重新同步");
  return response;
}

function initialPosition(me: Me): Position {
  const hash: Partial<Position> = parseHash(location.hash);
  let view: ViewMode = "week";
  let preferred = me.current_semester_id;
  try {
    if (localStorage.getItem("kb_view") === "day") view = "day";
    const saved = Number(localStorage.getItem("kb_sem"));
    if (me.semesters.some((item) => item.id === saved)) preferred = saved;
  } catch {
    /* Storage is optional. */
  }
  return {
    semesterId: hash.semesterId ?? preferred,
    week: hash.week,
    view: hash.view ?? view,
    day: hash.day ?? T.dayIndex(new Date()),
  };
}

export function useSchedule(me: Me, onMeChange: (patch: Partial<Me>) => void) {
  const [position, setPosition] = useState(() => initialPosition(me));
  const { semesterId, day, view } = position;
  const [data, setData] = useState<ScheduleData>({ semesterId, loading: true });
  const [attempt, setAttempt] = useState(0);
  const [refreshing, setRefreshing] = useState(false);
  const [now, setNow] = useState(() => new Date());
  const { toast } = useFeedback();
  const { timetable, loading, error } = data;
  const [calendarWeeks, setCalendarWeeks] = useState<Record<number, number>>({});
  const rememberWeeks = useCallback(
    (weeks: number) => {
      setCalendarWeeks((prev) => (prev[semesterId] === weeks ? prev : { ...prev, [semesterId]: weeks }));
      try {
        sessionStorage.setItem(`kb_term_weeks_${semesterId}`, String(weeks));
      } catch {
        /* Storage is optional. */
      }
    },
    [semesterId],
  );
  const maxWeek = Math.max(maxWeekOf(timetable), calendarWeeks[semesterId] ?? savedWeekCount(semesterId));
  const currentWeek =
    timetable?.week1_monday && semesterId === me.current_semester_id
      ? T.weekOf(now, timetable.week1_monday)
      : null;
  // An absent week means follow today's date. A deep link or manual change pins the week.
  const week = T.clamp(position.week ?? currentWeek ?? 1, 1, maxWeek);
  const monday = timetable?.week1_monday ? T.weekStart(timetable.week1_monday, week) : null;
  const lessons = useMemo<LessonItem[]>(
    () => (timetable ? lessonsOfWeek(timetable, week) : []),
    [timetable, week],
  );

  useEffect(() => {
    const update = () => setNow(new Date());
    const timer = window.setInterval(update, 60_000);
    document.addEventListener("visibilitychange", update);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", update);
    };
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    async function load() {
      setData({ semesterId, loading: true });
      try {
        const response = await fetchTimetable(semesterId, signal);
        if (!signal.aborted) setData({ semesterId, loading: false, timetable: response });
      } catch (err) {
        if (!signal.aborted)
          setData({
            semesterId,
            loading: false,
            error: err instanceof ApiError && err.status === 404 ? undefined : errorMessage(err),
          });
      }
    }
    void load();
    return () => controller.abort();
  }, [semesterId, attempt]);

  // Background sync was queued by /api/me. Keep the existing view until a newer snapshot is ready.
  useEffect(() => {
    if (!me.refresh_pending || semesterId !== me.current_semester_id || loading || error || refreshing)
      return;
    const controller = new AbortController();
    const { signal } = controller;
    const deadline = Date.now() + 120_000;
    let timer: number;
    function scheduleCheck() {
      if (!signal.aborted && Date.now() < deadline) timer = window.setTimeout(check, 15_000);
    }
    async function check() {
      if (signal.aborted) return;
      if (document.hidden) return scheduleCheck();
      try {
        const latest = await api.get<Me>("api/me", { signal });
        if (signal.aborted || latest.csrf !== me.csrf) return;
        if (latest.refresh_pending) return scheduleCheck();
        if (latest.status === "ok" && (latest.last_success_at ?? 0) > (timetable?.fetched_at ?? 0)) {
          const updated = await fetchTimetable(semesterId, signal);
          if (signal.aborted) return;
          setData({ semesterId, loading: false, timetable: updated });
        }
        onMeChange(latest);
      } catch {
        // A transient connection error must not replace an already usable schedule.
        scheduleCheck();
      }
    }
    scheduleCheck();
    return () => {
      controller.abort();
      window.clearTimeout(timer);
    };
  }, [
    me.refresh_pending,
    me.current_semester_id,
    me.csrf,
    semesterId,
    loading,
    error,
    refreshing,
    timetable?.fetched_at,
    onMeChange,
  ]);

  useEffect(() => {
    if (loading || error) return;
    document.title = timetable ? `第 ${week} 周 · 南财课表` : "南财课表";
    const hash = buildHash({ semesterId, week, day, view });
    history.replaceState(null, "", location.pathname + location.search + hash);
    try {
      if (timetable) localStorage.setItem("kb_sem", String(semesterId));
      localStorage.setItem("kb_view", view);
    } catch {
      /* private browsing */
    }
  }, [loading, error, timetable, semesterId, week, day, view]);

  const change = useCallback((patch: Partial<Position>) => {
    setPosition((prev) => ({ ...prev, ...patch }));
  }, []);

  const chooseSemester = useCallback(
    (id: number, today = false) => {
      if (id !== semesterId) setData({ semesterId: id, loading: true });
      change({ semesterId: id, week: today ? undefined : 1, day: today ? T.dayIndex(new Date()) : day });
    },
    [semesterId, day, change],
  );

  const jumpToday = useCallback(() => {
    if (semesterId === me.current_semester_id && currentWeek === null && !loading) {
      toast("当前学期没有校历，暂时无法定位今天", "info");
      return;
    }
    chooseSemester(me.current_semester_id, true);
  }, [semesterId, me.current_semester_id, currentWeek, loading, toast, chooseSemester]);

  useEffect(() => {
    function keydown(event: KeyboardEvent) {
      const target = event.target;
      if (
        event.defaultPrevented ||
        event.isComposing ||
        event.metaKey ||
        event.ctrlKey ||
        event.altKey ||
        (target instanceof HTMLElement &&
          (target.isContentEditable || target.matches("input,textarea,select"))) ||
        document.querySelector('[aria-modal="true"]')
      )
        return;
      if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
        if (loading) return;
        event.preventDefault();
        const step = event.key === "ArrowRight" ? 1 : -1;
        if (view === "week") change({ week: T.clamp(week + step, 1, maxWeek) });
        else {
          const next = (week - 1) * 7 + day + step;
          if (next >= 0 && next < maxWeek * 7) change({ week: Math.floor(next / 7) + 1, day: next % 7 });
        }
      } else if (event.key.toLowerCase() === "t") jumpToday();
      else if (event.key.toLowerCase() === "w") change({ view: "week" });
      else if (event.key.toLowerCase() === "d") change({ view: "day" });
    }
    document.addEventListener("keydown", keydown);
    return () => document.removeEventListener("keydown", keydown);
  }, [change, jumpToday, loading, view, week, maxWeek, day]);

  async function refresh() {
    if (refreshing || loading) return;
    setRefreshing(true);
    try {
      const result = await api.post<Snapshot>("api/refresh", { semester_id: semesterId });
      if (result.account) onMeChange(result.account);
      const updated = result.timetable;
      // A user can browse a different semester while the upstream sync completes.
      if (updated && updated.semester_id === semesterId) {
        setData((prev) =>
          prev.loading || prev.semesterId !== semesterId
            ? prev
            : { semesterId, loading: false, timetable: updated },
        );
      }
      if (result.ok === false)
        toast(result.message || result.account?.last_error || "刷新失败，请稍后重试", "error");
      else toast(result.cached ? "课表已经是最新的" : "课表已更新", "success");
    } catch (err) {
      toast(errorMessage(err), "error");
    } finally {
      setRefreshing(false);
    }
  }

  return {
    semesterId,
    week,
    maxWeek,
    rememberWeeks,
    day,
    view,
    loading,
    refreshing,
    error,
    timetable,
    lessons,
    monday,
    now,
    currentWeek: currentWeek === week,
    change,
    chooseSemester,
    jumpToday,
    refresh,
    retry: () => setAttempt((n) => n + 1),
  };
}
export type ScheduleState = ReturnType<typeof useSchedule>;
