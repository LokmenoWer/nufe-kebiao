import { useCallback, useEffect, useMemo, useRef, useState, type DragEvent } from "react";
import { AlertCircle, ArrowDown, ArrowUp, Check, CheckCircle2, ChevronRight, CircleDot, Clock3, Copy, Download, GripVertical, Info, Laptop, ListChecks, LoaderCircle, Plus, RefreshCw, Search, ShieldCheck, Sparkles, Trash2, Wifi, X, Zap } from "lucide-react";
import { api, getCsrfToken, withQuery } from "../api";
import { useFeedback } from "../components/Feedback";
import { EmptyState, PageHeading, Spinner, cx } from "../components/UI";
import * as T from "../lib/time.js";
import { CHOICE_LIMIT, pendingLessonIds, planPollDelay, reorderChoiceIds, selectionPlanBody } from "../lib/selection.js";
import type { Me, SelectionLesson, SelectionPlan, SelectionTab, SelectionTurn } from "../types";

const MODE_LABELS = { single: "单门模式", race: "并行抢一门", multiple: "多门模式" };
const RACE_RULE = "本地助手 1.6.0 起，首轮按列表顺序对每个志愿提交一次，不等回复，请求可能全部送达。服务器和 1.5.0 版助手分批并行提交。确认选中后不再追加请求。";
const PLAN_STATUS: Record<string, [string, string]> = {
  scheduled: ["等待选课开放", "scheduled"], running: ["正在抢课", "running"], monitoring: ["等待第一志愿空位", "running"],
  success: ["选课成功", "success"], failed: ["需要处理", "failed"], cancelled: ["已取消", "cancelled"],
};
const EVENT_STAGE: Record<string, string> = { submit: "提交选课", poll: "查询结果", result: "选课结果", reconcile: "核对课表", schedule: "等待执行", internal: "系统错误", drop: "退掉备选", restore: "恢复备选" };
const EVENT_STATUS: Record<string, string> = { started: "已发起", accepted: "已受理", resume: "继续查询", stopped: "已停止", success: "成功", retryable: "可重试", rejected: "未通过", retry: "等待重试", failed: "失败" };

function fallbackCopyText(text: string): boolean {
  const area = document.createElement("textarea");
  area.value = text;
  area.readOnly = true;
  area.style.position = "fixed";
  area.style.left = "-9999px";
  area.style.top = "0";
  area.style.opacity = "0";
  try {
    document.body.append(area);
    area.focus();
    area.select();
    return document.execCommand("copy");
  } catch {
    return false;
  } finally {
    area.remove();
  }
}

function raceNotice(limit?: number) {
  const prefix = limit && limit > 1 ? `本批次限选 ${limit} 门` : "若批次允许多选";
  return `学校受理顺序可能与志愿顺序不同。${prefix}，可能选中多门，系统不会自动退课。`;
}

function checkingRaceResult(plan: SelectionPlan) {
  return plan.mode === "race" && Boolean(plan.selected_lesson_id || plan.selected_lesson_ids?.length);
}

function planStatus(plan: SelectionPlan): [string, string] {
  const selected = plan.selected_lesson_ids?.length || 0;
  if (plan.mode === "race" && selected) {
    if (plan.status === "failed") return ["已有选中课程 · 请核对结果", "failed"];
    if (pendingLessonIds(plan).length) return [`已选中 ${selected} 门 · 正在核对其余请求`, "running"];
    if (selected > 1) return [`已选中 ${selected} 门 · 请核对结果`, "success"];
  }
  if (selected && plan.mode === "multiple" && ["scheduled", "running"].includes(plan.status)) return [`已选 ${selected} / ${plan.limit_count || plan.target_count || "?"} 门 · 继续`, "running"];
  if (plan.status === "failed" && selected) return ["部分选中", "partial"];
  if (plan.status === "scheduled" && plan.next_attempt_at) return ["持续重试中", "running"];
  return PLAN_STATUS[plan.status] || [plan.status, "scheduled"];
}

export function Selection({ me, onOpenVpn }: { me: Me; onOpenVpn: () => void }) {
  const [tab, setTab] = useState<"plans" | "assistant">("plans");
  const [turns, setTurns] = useState<SelectionTurn[]>([]);
  const [plans, setPlans] = useState<SelectionPlan[]>([]);
  const [turnId, setTurnId] = useState<number | null>(null);
  const [lessons, setLessons] = useState<SelectionLesson[]>([]);
  const [knownLessons, setKnownLessons] = useState<Map<number, SelectionLesson>>(() => new Map());
  const [tabs, setTabs] = useState<SelectionTab[]>([]);
  const [activeScope, setActiveScope] = useState<string>("");
  const [chosen, setChosen] = useState<number[]>([]);
  const [mode, setMode] = useState<SelectionPlan["mode"]>("single");
  const [monitorFirst, setMonitorFirst] = useState(false);
  const [query, setQuery] = useState("");
  const [loading, setLoading] = useState(true);
  const [catalogLoading, setCatalogLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [dragId, setDragId] = useState<number | null>(null);
  const [dragBehavior, setDragBehavior] = useState<"insert" | "swap">("insert");
  const [copyingId, setCopyingId] = useState<number | null>(null);
  const [copiedId, setCopiedId] = useState<number | null>(null);
  const [manualCurl, setManualCurl] = useState<{ name: string; command: string } | null>(null);
  const copiedTimer = useRef<number | null>(null);
  const countLoading = useRef(false);
  const mounted = useRef(true);
  const { toast, confirm } = useFeedback();
  const currentTurn = turns.find((turn) => turn.id === turnId) || null;
  const currentPlan = plans.find((plan) => plan.turn_id === turnId && plan.status !== "cancelled") || null;
  const locked = Boolean(currentPlan && (["running", "monitoring"].includes(currentPlan.status) || pendingLessonIds(currentPlan).length));
  const planBody = selectionPlanBody(currentTurn, chosen, mode, monitorFirst);

  const loadTurns = useCallback(async (manual = false) => {
    setLoading(true); setError("");
    try {
      const data = await api.get<any>("api/course-selection/turns");
      if (!mounted.current) return;
      setTurns(data.turns || []);
      setPlans(data.plans || []);
      if (manual) toast("选课批次已刷新", "success");
    } catch (err) { if (mounted.current) setError((err as Error).message); }
    finally { if (mounted.current) setLoading(false); }
  }, [toast]);

  const loadPlans = useCallback(async () => {
    try {
      const data = await api.get<any>("api/course-selection/plans");
      if (mounted.current) setPlans(data.plans || []);
    } catch { /* polling retains the current view */ }
  }, []);

  useEffect(() => {
    mounted.current = true;
    void loadTurns();
    void loadPlans();
    return () => {
      mounted.current = false;
      if (copiedTimer.current !== null) { window.clearTimeout(copiedTimer.current); copiedTimer.current = null; }
    };
  }, [loadTurns, loadPlans]);

  useEffect(() => {
    let stopped = false;
    let timer: number;
    const schedule = () => {
      const delay = planPollDelay(plans);
      if (delay == null || stopped) return;
      timer = window.setTimeout(async () => {
        await loadPlans();
        schedule();
      }, delay);
    };
    schedule();
    return () => { stopped = true; window.clearTimeout(timer); };
  }, [plans, loadPlans]);

  const refreshCounts = useCallback(async () => {
    if (!lessons.length || countLoading.current || document.hidden || tab !== "plans") return;
    countLoading.current = true;
    try {
      const data = await api.get<any>(withQuery("api/course-selection/lesson-counts", { lesson_ids: lessons.map((lesson) => lesson.id).join(",") }));
      if (!mounted.current) return;
      setLessons((items) => items.map((lesson) => Object.hasOwn(data.counts || {}, String(lesson.id)) ? { ...lesson, selected_count: data.counts[lesson.id] } : lesson));
    } catch { /* retry on next interval */ }
    finally { countLoading.current = false; }
  }, [lessons, tab]);

  useEffect(() => {
    if (!lessons.length || tab !== "plans") return;
    const timer = window.setInterval(refreshCounts, 5000);
    void refreshCounts();
    return () => window.clearInterval(timer);
  }, [lessons.length, tab]);

  const loadCatalog = useCallback(async (turn: SelectionTurn, scope?: string) => {
    setCatalogLoading(true); setError("");
    try {
      const data = await api.get<any>(withQuery(`api/course-selection/turns/${turn.id}/lessons`, { student_id: turn.student_id, ...(scope ? { scope } : {}) }));
      if (!mounted.current) return;
      const items: SelectionLesson[] = data.lessons || [];
      setLessons(items);
      setTabs(data.tabs || []);
      setActiveScope(data.active_scope || "");
      setKnownLessons((prev) => {
        const next = new Map(prev);
        for (const item of items) next.set(item.id, item);
        return next;
      });
      if (data.truncated) setError("课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。");
    } catch (err) { if (mounted.current) setError((err as Error).message); }
    finally { if (mounted.current) setCatalogLoading(false); }
  }, []);

  const selectTurn = async (id: number) => {
    setTurnId(id); setLessons([]); setKnownLessons(new Map()); setTabs([]); setActiveScope(""); setChosen([]); setManualCurl(null);
    const turn = turns.find((item) => item.id === id);
    const plan = plans.find((item) => item.turn_id === id && item.status !== "cancelled");
    if (plan && ["scheduled", "failed", "running", "monitoring"].includes(plan.status)) setChosen((plan.lessons || []).map((lesson) => lesson.id));
    const defaultMode = (turn?.limit_count || 1) > 1 ? "multiple" : "single";
    setMode(plan?.mode || (!currentTurn && mode === "race" ? "race" : defaultMode));
    setMonitorFirst(Boolean(plan?.mode === "single" && plan.monitor_first));
    if (!turn) return;
    await loadCatalog(turn);
  };

  const switchScope = async (scope: string) => {
    if (!currentTurn || scope === activeScope) return;
    setManualCurl(null);
    await loadCatalog(currentTurn, scope);
  };

  const lessonMap = useMemo(() => {
    const map = new Map<number, SelectionLesson>();
    for (const lesson of currentPlan?.lessons || []) map.set(lesson.id, lesson);
    for (const [id, lesson] of knownLessons) map.set(id, lesson);
    for (const lesson of lessons) map.set(lesson.id, lesson);
    return map;
  }, [lessons, knownLessons, currentPlan]);
  const showDefaultScope = activeScope === "default" || tabs.filter((item) => ["plan", "public", "retake"].includes(item.id)).length > 1;
  const filtered = lessons.filter((lesson) => !query.trim() || [lesson.name, lesson.course_name, lesson.code, lesson.time, ...(lesson.teachers || [])].join(" ").toLowerCase().includes(query.trim().toLowerCase()));

  const add = (id: number) => {
    if (!chosen.includes(id) && chosen.length < CHOICE_LIMIT) setChosen([...chosen, id]);
  };
  const copyCurl = async (lesson: SelectionLesson) => {
    if (!currentTurn || copyingId === lesson.id) return;
    setCopyingId(lesson.id);
    const pending = api.post<{ curl: string }>("api/course-selection/curl", {
      student_id: currentTurn.student_id,
      turn_id: currentTurn.id,
      lesson_id: lesson.id,
      schedule_group_id: lesson.schedule_group_id ?? null,
      course_pack: lesson.course_pack ?? null,
    }).then((data) => {
      if (!data?.curl) throw new Error("未能生成 cURL 命令");
      return data.curl;
    });
    const markCopied = () => {
      if (!mounted.current) return;
      setManualCurl(null);
      setCopiedId(lesson.id);
      if (copiedTimer.current !== null) window.clearTimeout(copiedTimer.current);
      copiedTimer.current = window.setTimeout(() => {
        if (mounted.current) setCopiedId((prev) => prev === lesson.id ? null : prev);
        copiedTimer.current = null;
      }, 2000);
      toast("已复制 cURL 请求（含当前登录凭证，请勿分享）", "success");
    };
    try {
      if (typeof ClipboardItem !== "undefined" && navigator.clipboard?.write) {
        await navigator.clipboard.write([new ClipboardItem({ "text/plain": pending.then((text) => new Blob([text], { type: "text/plain" })) })]);
      } else if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(await pending);
      } else {
        if (!fallbackCopyText(await pending)) throw new Error("clipboard unavailable");
      }
      markCopied();
    } catch {
      let command = "";
      try {
        command = await pending;
      } catch (err) {
        if (mounted.current) toast((err as Error).message, "error");
        return;
      }
      if (fallbackCopyText(command)) {
        markCopied();
      } else if (mounted.current) {
        setManualCurl({ name: lesson.name, command });
        toast("浏览器限制写入剪贴板，请在下方手动复制 cURL", "info");
      }
    } finally {
      if (mounted.current) setCopyingId((prev) => prev === lesson.id ? null : prev);
    }
  };
  const move = (index: number, delta: number) => {
    const target = index + delta;
    if (target < 0 || target >= chosen.length) return;
    const next = [...chosen];
    [next[index], next[target]] = [next[target], next[index]];
    setChosen(next);
  };
  const drop = (event: DragEvent, targetId: number) => {
    event.preventDefault();
    if (dragId === null || dragId === targetId) return;
    const rect = event.currentTarget.getBoundingClientRect();
    const after = event.clientY > rect.top + rect.height / 2;
    setChosen(reorderChoiceIds(chosen, dragId, targetId, after, dragBehavior));
    setDragId(null);
  };

  const save = async () => {
    if (!planBody || locked || saving) return;
    if (mode === "race" && !await confirm({
      title: `并行提交这 ${chosen.length} 个志愿？`,
      message: RACE_RULE + raceNotice(currentTurn?.limit_count),
      confirmText: "保存并行计划",
    })) return;
    if (mode === "single" && monitorFirst && !await confirm({ title: "允许自动退掉备选课程？", message: "第一志愿出现空位后，系统会先退掉备选课程再尝试选课；如果没有抢到，会尝试恢复备选。恢复失败时，两门课程都可能未选中，请立即前往教务系统处理。", confirmText: "允许自动退课", danger: true })) return;
    setSaving(true);
    try {
      const plan = await api.put<SelectionPlan>("api/course-selection/plans", planBody);
      setPlans((items) => [...items.filter((item) => item.id !== plan.id), plan]);
      toast(mode === "race" ? "并行计划已保存，选课开放后自动开始" : "抢课计划已保存，将在选课开放后按志愿顺序尝试", "success");
    } catch (err) { toast((err as Error).message, "error"); }
    finally { setSaving(false); }
  };

  const runPlan = async (plan: SelectionPlan) => {
    const checking = checkingRaceResult(plan);
    const message = checking ? "已有志愿选中，只核对已发出的其他请求，不再提交新志愿。"
      : plan.mode === "race" ? "服务器将按列表分批并行提交，确认选中一门后停止新提交。" + raceNotice(plan.limit_count)
      : plan.mode === "multiple" ? `将按志愿顺序尝试未选中的课程，达到本批次限选 ${plan.limit_count || plan.target_count || "?"} 门即完成。`
      : "将按志愿顺序尝试，直到选课成功或批次结束。";
    if (!await confirm({ title: checking ? "继续核对选课结果？" : "开始抢课？", message, confirmText: checking ? "继续核对" : "开始抢课" })) return;
    try {
      const next = await api.post<SelectionPlan>(`api/course-selection/plans/${plan.id}/run`);
      setPlans((items) => items.map((item) => item.id === next.id ? next : item));
      toast(checking ? "正在核对选课结果" : "抢课已开始", "success");
    } catch (err) { toast((err as Error).message, "error"); }
  };

  const cancelPlan = async (plan: SelectionPlan) => {
    const isSuccess = plan.status === "success";
    if (!await confirm(isSuccess ? {
      title: "移除已完成的选课记录？",
      message: "仅清除本站记录，不会影响教务系统中已选课程；如你已在教务系统退选，移除后可重新设置本批次计划。",
      confirmText: "移除记录",
      danger: false,
    } : {
      title: "取消这个抢课计划？",
      message: plan.turn_name ? `将取消“${plan.turn_name}”的抢课计划，已保存的志愿顺序也会被删除。` : "将取消这个抢课计划，已保存的志愿顺序也会被删除。",
      confirmText: "取消计划",
      danger: true,
    })) return;
    try {
      await api.post(`api/course-selection/plans/${plan.id}/cancel`);
      setPlans((items) => items.filter((item) => item.id !== plan.id));
      if (plan.turn_id === turnId) setChosen([]);
      toast(isSuccess ? "已移除完成记录" : "计划已取消", "success");
    } catch (err) { toast((err as Error).message, "error"); }
  };

  const activePlans = plans.filter((plan) => plan.status !== "cancelled");
  const runningCount = activePlans.filter((plan) => ["scheduled", "running", "monitoring"].includes(plan.status)).length;

  return <div className="selection-page">
    <PageHeading eyebrow="选课管理" title="安排志愿，自动尝试选课" description="选好批次和抢课模式，再把最想上的课排在前面。" actions={<button className="button secondary" aria-label={loading ? "正在刷新批次" : "刷新批次"} onClick={() => loadTurns(true)} disabled={loading}>{loading ? <Spinner /> : <RefreshCw />}<span>刷新批次</span></button>} />
    <div className="selection-summary"><div><span className="summary-icon"><Zap /></span><p>进行中的计划<strong>{runningCount}</strong></p></div><i /><div><span className="summary-icon lavender"><ListChecks /></span><p>已创建的计划<strong>{activePlans.length}</strong></p></div><i /><div><span className="summary-icon peach"><Wifi /></span><p>当前网络<strong className="small">{me.webvpn?.enabled ? "学校 VPN" : "直接连接"}</strong></p></div><button onClick={onOpenVpn}>网络设置 <ChevronRight /></button></div>
    <div className="selection-tabs" role="tablist"><button role="tab" aria-selected={tab === "plans"} onClick={() => setTab("plans")}><Zap /> 抢课计划{runningCount > 0 && <span>{runningCount}</span>}</button><button role="tab" aria-selected={tab === "assistant"} onClick={() => setTab("assistant")}><Laptop /> 本地助手</button></div>
    {tab === "assistant" ? <Assistant /> : <>
      {activePlans.length > 0 && <section className="plan-section"><div className="section-title"><div><span className="eyebrow">已有计划</span><h2>我的抢课计划</h2></div><span>{activePlans.length} 个计划</span></div><div className="plan-list">{activePlans.map((plan) => <PlanCard plan={plan} key={plan.id} onRun={() => runPlan(plan)} onCancel={() => cancelPlan(plan)} />)}</div></section>}
      <section className="selection-builder">
        <div className="builder-head">
          <div><span className="eyebrow">志愿设置</span><h2>{activePlans.length ? "调整志愿" : "创建抢课计划"}</h2></div>
          <div className="segmented" role="group" aria-label="抢课模式">
            {(["single", "race", "multiple"] as const).map((value) =>
              <button key={value} disabled={locked} aria-pressed={mode === value} className={mode === value ? "active" : ""}
                onClick={() => { setMode(value); if (value !== "single") setMonitorFirst(false); }}>
                {value === "race" && <Zap />}{MODE_LABELS[value]}
              </button>
            )}
          </div>
        </div>
        <div className="builder-note" aria-live="polite">
          {mode === "race" ? <>
            <strong>加入 2–{CHOICE_LIMIT} 个志愿。</strong>{RACE_RULE}
            <p className="race-notice">{raceNotice(currentTurn?.limit_count)}</p>
          </> : mode === "multiple"
            ? `本批次最多选 ${currentTurn?.limit_count || "多"} 门，可排 1–${CHOICE_LIMIT} 个志愿。达到限选门数即完成。`
            : "按志愿顺序尝试，抢到 1 门即完成。未选中才尝试下一项。"}
        </div>
        <div className="turn-picker"><label className="field"><span>选择选课批次</span><select className="select" value={turnId || ""} onChange={(e) => selectTurn(Number(e.target.value))} disabled={!turns.length}><option value="">{turns.length ? "请选择要参加的选课批次" : "当前没有可见选课批次"}</option>{turns.map((turn) => <option key={turn.id} value={turn.id}>{turn.name}</option>)}</select></label>{currentTurn && <div className="turn-info"><Clock3 /><div><strong>{currentTurn.start_text || T.formatDateTime(currentTurn.start_at)}</strong><span>{(currentTurn.rules || []).join(" · ") || "请遵守学校选课规则"}</span></div></div>}</div>
        {error && <div className="form-error-block"><AlertCircle />{error}</div>}
        {currentTurn && <div className="selection-workspace">
          <section className="lesson-browser">{tabs.length > 1 && <div className="scope-tabs" role="tablist" aria-label="课程分类">{showDefaultScope && <button role="tab" aria-selected={activeScope === "default"} className={cx(activeScope === "default" && "active")} disabled={catalogLoading} onClick={() => switchScope("default")}>默认</button>}{tabs.map((item) => <button key={item.id} role="tab" aria-selected={activeScope === item.id} className={cx(activeScope === item.id && "active")} disabled={catalogLoading} onClick={() => switchScope(item.id)}>{item.label}</button>)}</div>}<div className="browser-tools"><div className="search-field"><Search /><input type="search" placeholder="搜索课程、教师或时间" value={query} onChange={(e) => setQuery(e.target.value)} /></div><span>{filtered.length} 个教学班</span></div>{manualCurl && <div className="manual-curl-box"><div className="manual-curl-head"><span>{manualCurl.name} · 手动复制 cURL（含当前登录凭证，请勿分享）</span><button type="button" className="button small ghost" onClick={() => setManualCurl(null)} aria-label="关闭"><X /></button></div><textarea className="manual-copy" readOnly value={manualCurl.command} onFocus={(e) => e.currentTarget.select()} aria-label="选课 cURL 命令，手动全选复制" /></div>}<div className="lesson-catalog">{catalogLoading ? <div className="center-loading"><Spinner /> 正在读取可选教学班…</div> : filtered.length ? filtered.map((lesson) => {
            const rank = chosen.indexOf(lesson.id);
            const full = lesson.selected_count !== undefined && lesson.limit_count !== undefined && lesson.selected_count >= lesson.limit_count;
            return <article className={cx("catalog-lesson", rank >= 0 && "added")} key={lesson.id}><div className="catalog-main"><div><strong>{lesson.name}</strong><code>{lesson.code}</code></div><p>{lesson.course_name}</p><div className="catalog-meta"><span>{(lesson.teachers || []).join("、") || "教师待定"}</span><span>{lesson.time || "时间待定"}</span><span>{lesson.campus || "校区待定"}</span></div><span className={cx("enrollment", full && "full", lesson.selected_count !== undefined && !full && "available")}>已选 {lesson.selected_count ?? "—"} / {lesson.limit_count ?? "—"}{full && " · 已满"}</span></div><div className="catalog-actions"><button type="button" className={cx("button small ghost catalog-curl", copiedId === lesson.id && "copied")} title="拷贝为可直接执行的 cURL 选课请求" aria-label={`拷贝 ${lesson.name} 为 cURL`} disabled={copyingId === lesson.id} onClick={() => void copyCurl(lesson)}>{copyingId === lesson.id ? <Spinner /> : copiedId === lesson.id ? <Check /> : <Copy />}<span>{copiedId === lesson.id ? "已复制" : "cURL"}</span></button><button className={cx("button small", rank >= 0 ? "secondary" : "primary")} disabled={locked || lesson.selected || rank >= 0 || chosen.length >= CHOICE_LIMIT} onClick={() => add(lesson.id)}>{lesson.selected ? "已选" : rank >= 0 ? <><Check /> 第 {rank + 1} 志愿</> : <><Plus /> 加入</>}</button></div></article>;
          }) : <EmptyState icon={<Search />} title="没有匹配的课程" text="换个关键词试试，或稍后再刷新批次。" />}</div></section>
          <section className="preference-panel"><div className="preference-head"><div><span className="eyebrow">优先顺序</span><h3>志愿顺序 <span>{chosen.length} / {CHOICE_LIMIT}</span></h3></div><GripVertical /></div><div className="preference-tip"><span>拖拽卡片或使用箭头调整优先级</span><button onClick={() => setDragBehavior(dragBehavior === "insert" ? "swap" : "insert")}>{dragBehavior === "insert" ? "拖动：插入" : "拖动：互换"}</button></div>{mode === "single" && <div className="monitor-option"><label className="check-row"><input type="checkbox" disabled={locked} checked={monitorFirst} onChange={(e) => setMonitorFirst(e.target.checked)} /><span>有空位时自动换到第一志愿 <small>仅本地助手</small></span></label>{monitorFirst && <p><Info />第一志愿有空位才退备选；未抢到会自动恢复备选。</p>}</div>}<div className="preference-list">{chosen.length ? chosen.map((id, index) => {
            const lesson = lessonMap.get(id) || { id, name: `教学班 ${id}` } as SelectionLesson;
            return <article className={cx("preference-item", dragId === id && "dragging")} draggable={!locked} onDragStart={() => setDragId(id)} onDragEnd={() => setDragId(null)} onDragOver={(e) => e.preventDefault()} onDrop={(e) => drop(e, id)} key={id}><GripVertical className="drag-handle" /><span className="preference-rank">{index + 1}</span><div><strong>{lesson.name}</strong><span>{(lesson.teachers || []).join("、") || "教师待定"}</span><small>{[lesson.code, lesson.course_name, lesson.time || "时间待定", lesson.campus].filter(Boolean).join(" · ")}</small></div><div className="preference-actions"><button disabled={locked || index === 0} onClick={() => move(index, -1)} aria-label="上移"><ArrowUp /></button><button disabled={locked || index === chosen.length - 1} onClick={() => move(index, 1)} aria-label="下移"><ArrowDown /></button><button disabled={locked} onClick={() => setChosen(chosen.filter((item) => item !== id))} aria-label="移除"><X /></button></div></article>;
          }) : <div className="preference-empty"><ListChecks /><strong>还没有志愿</strong><span>从课程列表中加入</span><ArrowDown /></div>}</div>
            {!locked && <button className="button primary full save-plan" disabled={!planBody || saving} onClick={save}>
              {saving ? <Spinner /> : <Zap />}{saving ? "正在保存…" : mode === "race" && chosen.length < 2 ? "并行抢课至少需要 2 个志愿" : "保存抢课计划"}
            </button>}
          </section>
        </div>}
      </section>
    </>}
  </div>;
}

function PlanCard({ plan, onRun, onCancel }: { plan: SelectionPlan; onRun: () => void; onCancel: () => void }) {
  const [status, tone] = planStatus(plan);
  const selectedIds = plan.selected_lesson_ids || [];
  const pendingIds = pendingLessonIds(plan);
  const lessons = plan.lessons || [];
  const checking = checkingRaceResult(plan);
  const monitorOnly = plan.monitor_first && (selectedIds.length > 0 || plan.monitor_started) && !selectedIds.includes(lessons[0]?.id || -1);
  const now = Date.now() / 1000;
  const canRun = !monitorOnly && plan.start_at <= now && now <= plan.end_at;
  const runTitle = monitorOnly ? "请打开本地助手继续监控" : canRun ? "立即执行抢课计划" : "选课开放后可手动开始";
  const nextAttempt = plan.next_attempt_at ? T.formatDateTime(plan.next_attempt_at)
    : plan.status === "running" ? "正在进行" : plan.status === "monitoring" ? "等待本地助手"
    : plan.status === "scheduled" ? "等待执行" : "—";
  return <article className={`plan-card ${tone}`}>
    <div className="plan-band"><span><CircleDot />{status}</span><span>已尝试 {plan.attempts || 0} 轮</span></div>
    <div className="plan-content">
      <div className="plan-title">
        <div>
          <h3>{plan.turn_name || `批次 ${plan.turn_id}`}</h3>
          <p>{MODE_LABELS[plan.mode]}{plan.monitor_first ? " · 监控第一志愿" : ""}</p>
        </div>
        <div className="button-row">
          {["scheduled", "failed"].includes(plan.status) &&
            <button className="button small secondary" disabled={!canRun} title={runTitle} onClick={onRun}>
              <Zap />{checking ? "继续核对" : plan.status === "failed" ? "重试" : "立即抢课"}
            </button>}
          {["scheduled", "failed", "monitoring", "success"].includes(plan.status) &&
            <button className="button small ghost" disabled={!!pendingIds.length} title={pendingIds.length ? "请等待学校确认已提交的请求" : undefined} onClick={onCancel}>
              <Trash2 /> {plan.status === "success" ? "移除记录" : "取消计划"}
            </button>}
        </div>
      </div>
      <div className="plan-metrics">
        <div><span>开放时间</span><strong>{T.formatDateTime(plan.start_at)}</strong></div>
        <div><span>{checking ? "下次核对" : "下次尝试"}</span><strong>{nextAttempt}</strong></div>
        <div><span>选课结果</span><strong className={plan.result_text ? "success-text" : ""}>{plan.result_text || "尚未选中"}</strong></div>
      </div>
      <ol className="plan-lessons">{lessons.map((lesson, index) => {
        const selected = selectedIds.includes(lesson.id) || lesson.id === plan.selected_lesson_id;
        const pending = pendingIds.includes(lesson.id);
        return <li className={cx(selected && "selected", pending && "pending")} key={lesson.id}>
          <span>{index + 1}</span><strong>{lesson.name}</strong>
          {plan.mode === "race" && lesson.code && <code>{lesson.code}</code>}
          {selected && <CheckCircle2 aria-label="已选中" />}
          {pending && <small>待确认</small>}
        </li>;
      })}</ol>
      {plan.mode === "race" && selectedIds.length > 1 &&
        <div className="plan-feedback race-notice"><Info />有多个志愿选中。请到教务系统核对，系统不会自动退课。</div>}
      {plan.last_error && <div className={`plan-feedback ${plan.status === "failed" ? "error" : ""}`}><Info />{plan.last_error}</div>}
      {plan.events?.length ? <details className="plan-events">
        <summary><ListChecks /> 运行记录 · {plan.events.length}</summary>
        <ol>{[...plan.events].reverse().map((event, index) => {
          const rank = lessons.findIndex((lesson) => lesson.id === event.lesson_id);
          return <li key={`${event.time}-${index}`}><i /><div>
            <strong>
              {rank >= 0 && `第 ${rank + 1} 志愿 · ${lessons[rank].name} · `}
              {EVENT_STAGE[event.stage] || event.stage}<span>{EVENT_STATUS[event.status] || event.status}</span><time>{T.formatDateTime(event.time)}</time>
            </strong>
            {event.message && <p>{event.message}</p>}{event.request_id && <code>请求 {event.request_id}</code>}
          </div></li>;
        })}</ol>
      </details> : null}
    </div>
  </article>;
}

function Assistant() {
  const [platform, setPlatform] = useState(() => navigator.userAgent.toLowerCase().includes("mac") ? "macos-arm64" : navigator.userAgent.toLowerCase().includes("windows") ? "windows-amd64" : "linux-amd64");
  const [status, setStatus] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [downloading, setDownloading] = useState(false);
  const [syncing, setSyncing] = useState(false);
  const mounted = useRef(true);
  const { toast, confirm } = useFeedback();
  const load = useCallback(async () => {
    try {
      const next = await api.get("api/course-selection/assistant");
      if (mounted.current) setStatus(next);
    } catch (err) { if (mounted.current) toast((err as Error).message, "error"); }
    finally { if (mounted.current) setLoading(false); }
  }, [toast]);
  useEffect(() => {
    mounted.current = true;
    void load();
    return () => { mounted.current = false; };
  }, [load]);
  const online = Boolean(status?.last_seen_at && Date.now() / 1000 - status.last_seen_at < 45);
  const features: string[] = status?.features || [];
  const outdated = online && !["multiple", "preference_limit", "seat_swap", "race"].every((feature) => features.includes(feature));
  const raceSupport = !online ? "" : !features.includes("race")
    ? "当前版本不支持并行抢一门，服务器将代为执行。下载新版可在本机并行抢课。"
    : features.includes("parallel_first") ? "支持首轮并行提交全部志愿"
    : "当前助手支持分批并行。下载 1.6.0 版助手，首轮可并行提交全部志愿。";
  const download = async () => {
    setDownloading(true);
    try {
      const response = await fetch(`api/course-selection/assistant/package/${platform}`, { method: "POST", headers: { "X-CSRF-Token": getCsrfToken() || "" }, credentials: "same-origin" });
      if (!response.ok) { const body = await response.json().catch(() => null); throw new Error(body?.detail || "配对包生成失败"); }
      const url = URL.createObjectURL(await response.blob());
      const link = document.createElement("a"); link.href = url; link.download = `nufe-selection-helper-${platform}.zip`; document.body.append(link); link.click(); link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 1000);
      toast("助手已下载，解压后运行即可", "success"); await load();
    } catch (err) { toast((err as Error).message, "error"); }
    finally { setDownloading(false); }
  };
  const syncAssistant = async () => {
    if (syncing) return;
    setSyncing(true);
    try {
      const requested = await api.post<any>("api/course-selection/assistant/sync");
      if (!mounted.current) return;
      setStatus(requested);
      const targetSeq = Number(requested?.sync_seq || 0);
      let acked = Number(requested?.synced_seq || 0) >= targetSeq;
      for (let attempt = 0; !acked && attempt < 10 && mounted.current; attempt++) {
        await new Promise((resolve) => window.setTimeout(resolve, 500));
        if (!mounted.current) return;
        const next = await api.get<any>("api/course-selection/assistant");
        if (!mounted.current) return;
        setStatus(next);
        acked = Number(next?.synced_seq || 0) >= targetSeq;
      }
      if (!mounted.current) return;
      if (acked) toast("本地助手已同步最新抢课方案", "success");
      else toast(online ? "已发送同步请求，如使用旧版助手请重新下载或等待 1 秒自动同步" : "已记录同步请求，启动本地助手后将自动获取最新方案", "info");
    } catch (err) {
      if (mounted.current) toast((err as Error).message, "error");
    } finally {
      if (mounted.current) setSyncing(false);
    }
  };
  const statusDetail = [
    status?.last_seen_at ? `最近在线 ${T.formatDateTime(status.last_seen_at)}` : "下载个人配对包，解压并运行即可开始",
    status?.synced_at ? `已同步 ${T.formatDateTime(status.synced_at)}` : "",
    raceSupport,
  ].filter(Boolean).join(" · ");
  return <div className="assistant-layout"><section className="assistant-hero"><div className="assistant-illustration"><Laptop /><span><Zap /></span><i /><i /></div><span className="eyebrow">本地助手</span><h2>在自己的电脑上运行抢课</h2><p>本地助手使用你的电脑网络访问学校系统，适合需要通过校园网或学校 VPN 选课的情况。下载的配对文件仅供本人使用。</p><div className="assistant-features"><span><ShieldCheck /> 使用本人网络</span><span><RefreshCw /> 断线后继续</span><span><ListChecks /> 查看选课记录</span></div></section><section className="assistant-setup"><div className="assistant-status"><span className={online && !outdated ? "online" : ""} /><div><strong>{outdated ? "助手需要更新" : online ? "本地助手运行中" : status?.enabled ? "已配对，当前离线" : "尚未配对本地助手"}</strong><p>{statusDetail}</p></div></div><label className="field"><span>选择操作系统</span><select className="select" value={platform} onChange={(e) => setPlatform(e.target.value)}><option value="windows-amd64">Windows 64 位</option><option value="macos-arm64">macOS · Apple 芯片</option><option value="macos-amd64">macOS · Intel</option><option value="linux-amd64">Linux · x86_64</option><option value="linux-arm64">Linux · ARM64</option></select></label><button className="button primary full" disabled={downloading || loading} onClick={download}>{downloading ? <Spinner /> : <Download />}{downloading ? "正在生成配对包…" : "下载本地助手"}</button>{status?.enabled && <button className="button secondary full" disabled={syncing || loading} onClick={() => void syncAssistant()}>{syncing ? <Spinner /> : <RefreshCw />}{syncing ? "正在通知本地助手…" : "立即同步抢课方案"}</button>}<p className="form-hint">运行中按 r + 回车，或点上方按钮即可主动刷新方案，无需重启助手。配置文件包含你的账号凭证，请勿分享。</p>{status?.enabled && <button className="button ghost full" onClick={async () => { if (!await confirm({ title: "解绑本地助手？", message: "已下载的配置将立即失效。", confirmText: "解绑", danger: true })) return; try { await api.post("api/course-selection/assistant/revoke"); await load(); toast("本地助手已解绑", "success"); } catch (err) { toast((err as Error).message, "error"); } }}>解绑当前助手</button>}</section></div>;
}
