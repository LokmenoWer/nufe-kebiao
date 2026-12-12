import { useCallback, useEffect, useMemo, useRef, useState, type DragEvent } from "react";
import { AlertCircle, ArrowDown, ArrowUp, Check, CheckCircle2, ChevronRight, CircleDot, Clock3, Download, GripVertical, Info, Laptop, ListChecks, LoaderCircle, Plus, RefreshCw, Search, ShieldCheck, Sparkles, Trash2, Wifi, X, Zap } from "lucide-react";
import { api, getCsrfToken, withQuery } from "../api";
import { useFeedback } from "../components/Feedback";
import { EmptyState, PageHeading, Spinner, cx } from "../components/UI";
import * as T from "../lib/time.js";
import { reorderChoiceIds } from "../lib/selection.js";
import type { Me, SelectionLesson, SelectionPlan, SelectionTurn } from "../types";

const CHOICE_LIMIT = 10;
const PLAN_STATUS: Record<string, [string, string]> = {
  scheduled: ["待到点执行", "scheduled"], running: ["正在抢课", "running"], monitoring: ["监控第一志愿", "running"],
  success: ["选课成功", "success"], failed: ["需要处理", "failed"], cancelled: ["已取消", "cancelled"],
};
const EVENT_STAGE: Record<string, string> = { submit: "提交", poll: "查询", result: "结果", reconcile: "课表对账", schedule: "调度", internal: "内部错误", drop: "退课", restore: "恢复备选" };

function planStatus(plan: SelectionPlan): [string, string] {
  const selected = plan.selected_lesson_ids?.length || 0;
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
  const [chosen, setChosen] = useState<number[]>([]);
  const [mode, setMode] = useState<"single" | "multiple">("single");
  const [monitorFirst, setMonitorFirst] = useState(false);
  const [query, setQuery] = useState("");
  const [loading, setLoading] = useState(true);
  const [catalogLoading, setCatalogLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [dragId, setDragId] = useState<number | null>(null);
  const [dragBehavior, setDragBehavior] = useState<"insert" | "swap">("insert");
  const countLoading = useRef(false);
  const mounted = useRef(true);
  const { toast, confirm } = useFeedback();
  const currentTurn = turns.find((turn) => turn.id === turnId) || null;
  const currentPlan = plans.find((plan) => plan.turn_id === turnId && plan.status !== "cancelled") || null;
  const locked = Boolean(currentPlan && ["running", "monitoring", "success"].includes(currentPlan.status));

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
    return () => { mounted.current = false; };
  }, [loadTurns, loadPlans]);

  useEffect(() => {
    const active = plans.some((plan) => ["running", "monitoring"].includes(plan.status) || (plan.status === "scheduled" && plan.next_attempt_at && plan.end_at >= Date.now() / 1000));
    if (!active) return;
    const timer = window.setInterval(loadPlans, 2000);
    return () => window.clearInterval(timer);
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

  const selectTurn = async (id: number) => {
    setTurnId(id); setLessons([]); setChosen([]); setCatalogLoading(true); setError("");
    const turn = turns.find((item) => item.id === id);
    const plan = plans.find((item) => item.turn_id === id && item.status !== "cancelled");
    if (plan && ["scheduled", "failed", "running", "monitoring"].includes(plan.status)) setChosen((plan.lessons || []).map((lesson) => lesson.id));
    setMode(plan?.mode || ((turn?.limit_count || 1) > 1 ? "multiple" : "single"));
    setMonitorFirst(Boolean(plan?.monitor_first));
    if (!turn) return;
    try {
      const data = await api.get<any>(withQuery(`api/course-selection/turns/${id}/lessons`, { student_id: turn.student_id }));
      if (!mounted.current) return;
      setLessons(data.lessons || []);
      if (data.truncated) setError("课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。");
    } catch (err) { setError((err as Error).message); }
    finally { setCatalogLoading(false); }
  };

  const lessonMap = useMemo(() => new Map((lessons.length ? lessons : currentPlan?.lessons || []).map((lesson) => [lesson.id, lesson])), [lessons, currentPlan]);
  const filtered = lessons.filter((lesson) => !query.trim() || [lesson.name, lesson.course_name, lesson.code, lesson.time, ...(lesson.teachers || [])].join(" ").toLowerCase().includes(query.trim().toLowerCase()));

  const add = (id: number) => {
    if (!chosen.includes(id) && chosen.length < CHOICE_LIMIT) setChosen([...chosen, id]);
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
    if (!currentTurn || !chosen.length || saving) return;
    if (mode === "single" && monitorFirst && !await confirm({ title: "授权自动退备选？", message: "检测到第一志愿空位后才会自动退掉备选并抢课；未抢到会自动恢复备选。如果备选也恢复失败，可能两门都未选中，需要立即手动处理。", confirmText: "同意自动退课", danger: true })) return;
    setSaving(true);
    try {
      const plan = await api.put<SelectionPlan>("api/course-selection/plans", { student_id: currentTurn.student_id, turn_id: currentTurn.id, lesson_ids: chosen, mode, monitor_first: mode === "single" && monitorFirst, auto_drop: mode === "single" && monitorFirst });
      setPlans((items) => [...items.filter((item) => item.id !== plan.id), plan]);
      toast("志愿已保存，抢课计划已就绪", "success");
    } catch (err) { toast((err as Error).message, "error"); }
    finally { setSaving(false); }
  };

  const runPlan = async (plan: SelectionPlan) => {
    if (!await confirm({ title: "开始抢课？", message: plan.mode === "multiple" ? `将按志愿顺序尝试未选中的课程，达到本批次限选 ${plan.limit_count || plan.target_count || "?"} 门即完成。` : "将按志愿顺序尝试，直到选课成功或批次结束。", confirmText: "开始抢课" })) return;
    try {
      const next = await api.post<SelectionPlan>(`api/course-selection/plans/${plan.id}/run`);
      setPlans((items) => items.map((item) => item.id === next.id ? next : item));
      toast("抢课已开始", "success");
    } catch (err) { toast((err as Error).message, "error"); }
  };

  const cancelPlan = async (plan: SelectionPlan) => {
    if (!await confirm({ title: "取消这个抢课计划？", message: plan.turn_name || "已保存的志愿顺序将被取消。", confirmText: "取消计划", danger: true })) return;
    try {
      await api.post(`api/course-selection/plans/${plan.id}/cancel`);
      setPlans((items) => items.filter((item) => item.id !== plan.id));
      if (plan.turn_id === turnId) setChosen([]);
      toast("计划已取消", "success");
    } catch (err) { toast((err as Error).message, "error"); }
  };

  const activePlans = plans.filter((plan) => plan.status !== "cancelled");
  const runningCount = activePlans.filter((plan) => ["scheduled", "running", "monitoring"].includes(plan.status)).length;

  return <div className="selection-page">
    <PageHeading eyebrow="COURSE SELECTION" title="心仪课程，有序拿下" description="提前排好志愿，服务器会按顺序尝试。每一次执行都有记录。" actions={<button className="button secondary" aria-label={loading ? "正在刷新批次" : "刷新批次"} onClick={() => loadTurns(true)} disabled={loading}>{loading ? <Spinner /> : <RefreshCw />}<span>刷新批次</span></button>} />
    <div className="selection-summary"><div><span className="summary-icon"><Zap /></span><p>进行中的计划<strong>{runningCount}</strong></p></div><i /><div><span className="summary-icon lavender"><ListChecks /></span><p>已创建的计划<strong>{activePlans.length}</strong></p></div><i /><div><span className="summary-icon peach"><Wifi /></span><p>当前网络通道<strong className="small">{me.webvpn?.enabled ? "学校 VPN" : "校园网直连"}</strong></p></div><button onClick={onOpenVpn}>管理通道 <ChevronRight /></button></div>
    <div className="selection-tabs" role="tablist"><button role="tab" aria-selected={tab === "plans"} onClick={() => setTab("plans")}><Zap /> 抢课计划{runningCount > 0 && <span>{runningCount}</span>}</button><button role="tab" aria-selected={tab === "assistant"} onClick={() => setTab("assistant")}><Laptop /> 本地助手</button></div>
    {tab === "assistant" ? <Assistant /> : <>
      {activePlans.length > 0 && <section className="plan-section"><div className="section-title"><div><span className="eyebrow">MY PLANS</span><h2>我的抢课计划</h2></div><span>{activePlans.length} 个计划</span></div><div className="plan-list">{activePlans.map((plan) => <PlanCard plan={plan} key={plan.id} onRun={() => runPlan(plan)} onCancel={() => cancelPlan(plan)} />)}</div></section>}
      <section className="selection-builder">
        <div className="builder-head"><div><span className="eyebrow">NEW PREFERENCES</span><h2>{activePlans.length ? "调整志愿" : "创建抢课计划"}</h2></div><div className="segmented"><button disabled={locked} className={mode === "single" ? "active" : ""} onClick={() => { setMode("single"); }}>单门模式</button><button disabled={locked} className={mode === "multiple" ? "active" : ""} onClick={() => { setMode("multiple"); setMonitorFirst(false); }}>多门模式</button></div></div>
        <p className="builder-note">{mode === "multiple" ? `本批次最多选 ${currentTurn?.limit_count || "多"} 门，可排 1–10 个志愿。达到限选门数即完成。` : "按志愿顺序尝试，抢到 1 门即完成；未选中才尝试下一项。"}</p>
        <div className="turn-picker"><label className="field"><span>选择选课批次</span><select className="select" value={turnId || ""} onChange={(e) => selectTurn(Number(e.target.value))} disabled={!turns.length}><option value="">{turns.length ? "请选择要参加的选课批次" : "当前没有可见选课批次"}</option>{turns.map((turn) => <option key={turn.id} value={turn.id}>{turn.name}</option>)}</select></label>{currentTurn && <div className="turn-info"><Clock3 /><div><strong>{currentTurn.start_text || T.formatDateTime(currentTurn.start_at)}</strong><span>{(currentTurn.rules || []).join(" · ") || "请遵守学校选课规则"}</span></div></div>}</div>
        {error && <div className="form-error-block"><AlertCircle />{error}</div>}
        {currentTurn && <div className="selection-workspace">
          <section className="lesson-browser"><div className="browser-tools"><div className="search-field"><Search /><input type="search" placeholder="搜索课程、教师或时间" value={query} onChange={(e) => setQuery(e.target.value)} /></div><span>{filtered.length} 个教学班</span></div><div className="lesson-catalog">{catalogLoading ? <div className="center-loading"><Spinner /> 正在读取可选教学班…</div> : filtered.length ? filtered.map((lesson) => {
            const rank = chosen.indexOf(lesson.id);
            const full = lesson.selected_count !== undefined && lesson.limit_count !== undefined && lesson.selected_count >= lesson.limit_count;
            return <article className={cx("catalog-lesson", rank >= 0 && "added")} key={lesson.id}><div className="catalog-main"><div><strong>{lesson.name}</strong><code>{lesson.code}</code></div><p>{lesson.course_name}</p><div className="catalog-meta"><span>{(lesson.teachers || []).join("、") || "教师待定"}</span><span>{lesson.time || "时间待定"}</span><span>{lesson.campus || "校区待定"}</span></div><span className={cx("enrollment", full && "full", lesson.selected_count !== undefined && !full && "available")}>已选 {lesson.selected_count ?? "—"} / {lesson.limit_count ?? "—"}{full && " · 已满"}</span></div><button className={cx("button small", rank >= 0 ? "secondary" : "primary")} disabled={lesson.selected || rank >= 0 || chosen.length >= CHOICE_LIMIT} onClick={() => add(lesson.id)}>{lesson.selected ? "教务已选" : rank >= 0 ? <><Check /> 第 {rank + 1} 志愿</> : <><Plus /> 加入</>}</button></article>;
          }) : <EmptyState icon={<Search />} title="没有匹配的课程" text="换个关键词试试，或稍后再刷新批次。" />}</div></section>
          <section className="preference-panel"><div className="preference-head"><div><span className="eyebrow">PRIORITY</span><h3>志愿顺序 <span>{chosen.length} / {CHOICE_LIMIT}</span></h3></div><GripVertical /></div><div className="preference-tip"><span>拖拽卡片或使用箭头调整优先级</span><button onClick={() => setDragBehavior(dragBehavior === "insert" ? "swap" : "insert")}>{dragBehavior === "insert" ? "拖动：插入" : "拖动：互换"}</button></div>{mode === "single" && <div className="monitor-option"><label className="check-row"><input type="checkbox" disabled={locked} checked={monitorFirst} onChange={(e) => setMonitorFirst(e.target.checked)} /><span>有空位时自动换到第一志愿 <small>仅本地助手</small></span></label>{monitorFirst && <p><Info />第一志愿有空位才退备选；未抢到会自动恢复备选。</p>}</div>}<div className="preference-list">{chosen.length ? chosen.map((id, index) => {
            const lesson = lessonMap.get(id) || { id, name: `教学班 ${id}` } as SelectionLesson;
            return <article className={cx("preference-item", dragId === id && "dragging")} draggable={!locked} onDragStart={() => setDragId(id)} onDragEnd={() => setDragId(null)} onDragOver={(e) => e.preventDefault()} onDrop={(e) => drop(e, id)} key={id}><GripVertical className="drag-handle" /><span className="preference-rank">{index + 1}</span><div><strong>{lesson.name}</strong><span>{(lesson.teachers || []).join("、") || "教师待定"}</span><small>{[lesson.course_name, lesson.time || "时间待定", lesson.campus].filter(Boolean).join(" · ")}</small></div><div className="preference-actions"><button disabled={locked || index === 0} onClick={() => move(index, -1)} aria-label="上移"><ArrowUp /></button><button disabled={locked || index === chosen.length - 1} onClick={() => move(index, 1)} aria-label="下移"><ArrowDown /></button><button disabled={locked} onClick={() => setChosen(chosen.filter((item) => item !== id))} aria-label="移除"><X /></button></div></article>;
          }) : <div className="preference-empty"><ListChecks /><strong>还没有志愿</strong><span>从左侧课程列表中加入</span><ArrowDown /></div>}</div>{!locked && <button className="button primary full save-plan" disabled={!chosen.length || saving} onClick={save}>{saving ? <Spinner /> : <Zap />}{saving ? "正在保存…" : "保存并开始抢课"}</button>}</section>
        </div>}
      </section>
    </>}
  </div>;
}

function PlanCard({ plan, onRun, onCancel }: { plan: SelectionPlan; onRun: () => void; onCancel: () => void }) {
  const [status, tone] = planStatus(plan);
  const selectedIds = plan.selected_lesson_ids || [];
  const monitorOnly = plan.monitor_first && (selectedIds.length > 0 || plan.monitor_started) && !selectedIds.includes(plan.lessons?.[0]?.id || -1);
  const now = Date.now() / 1000;
  const canRun = !monitorOnly && ["scheduled", "failed"].includes(plan.status) && plan.start_at <= now && now <= plan.end_at;
  return <article className={`plan-card ${tone}`}><div className="plan-band"><span><CircleDot />{status}</span><span>已尝试 {plan.attempts || 0} 轮</span></div><div className="plan-content"><div className="plan-title"><div><h3>{plan.turn_name || `批次 ${plan.turn_id}`}</h3><p>{plan.mode === "multiple" ? "多门模式" : "单门模式"}{plan.monitor_first ? " · 监控第一志愿" : ""}</p></div><div className="button-row">{["scheduled", "failed"].includes(plan.status) && <button className="button small secondary" disabled={!canRun} title={monitorOnly ? "请运行本地助手继续" : canRun ? "立即提交" : "到选课开放时间后可手动执行"} onClick={onRun}><Zap />{plan.status === "failed" ? "重试" : "立即抢课"}</button>}{["scheduled", "failed", "monitoring"].includes(plan.status) && <button className="button small ghost" onClick={onCancel}><Trash2 /> 取消计划</button>}</div></div><div className="plan-metrics"><div><span>开放时间</span><strong>{T.formatDateTime(plan.start_at)}</strong></div><div><span>下次尝试</span><strong>{plan.next_attempt_at ? T.formatDateTime(plan.next_attempt_at) : plan.status === "running" ? "正在进行" : plan.status === "monitoring" ? "等待本地助手" : "等待调度"}</strong></div><div><span>选课结果</span><strong className={plan.result_text ? "success-text" : ""}>{plan.result_text || "尚未选中"}</strong></div></div><ol className="plan-lessons">{(plan.lessons || []).map((lesson, index) => {
    const selected = selectedIds.includes(lesson.id) || lesson.id === plan.selected_lesson_id;
    return <li className={selected ? "selected" : ""} key={lesson.id}><span>{index + 1}</span><strong>{lesson.name}</strong>{selected && <CheckCircle2 />}</li>;
  })}</ol>{plan.last_error && <div className={`plan-feedback ${plan.status === "failed" ? "error" : ""}`}><Info />{plan.last_error}</div>}{plan.events?.length ? <details className="plan-events"><summary><ListChecks /> 运行记录 · {plan.events.length}</summary><ol>{[...plan.events].reverse().map((event, index) => <li key={`${event.time}-${index}`}><i /><div><strong>{EVENT_STAGE[event.stage] || event.stage}<span>{event.status}</span><time>{T.formatDateTime(event.time)}</time></strong>{event.message && <p>{event.message}</p>}{event.request_id && <code>请求 {event.request_id}</code>}</div></li>)}</ol></details> : null}</div></article>;
}

function Assistant() {
  const [platform, setPlatform] = useState(() => navigator.userAgent.toLowerCase().includes("mac") ? "macos-arm64" : navigator.userAgent.toLowerCase().includes("windows") ? "windows-amd64" : "linux-amd64");
  const [status, setStatus] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [downloading, setDownloading] = useState(false);
  const { toast, confirm } = useFeedback();
  const load = useCallback(async () => {
    try { setStatus(await api.get("api/course-selection/assistant")); }
    catch (err) { toast((err as Error).message, "error"); }
    finally { setLoading(false); }
  }, [toast]);
  useEffect(() => { void load(); }, [load]);
  const online = Boolean(status?.last_seen_at && Date.now() / 1000 - status.last_seen_at < 45);
  const outdated = online && !["multiple", "preference_limit", "seat_swap"].every((feature) => (status.features || []).includes(feature));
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
  return <div className="assistant-layout"><section className="assistant-hero"><div className="assistant-illustration"><Laptop /><span><Zap /></span><i /><i /></div><span className="eyebrow">LOCAL HELPER</span><h2>让抢课跑在你的电脑上</h2><p>本地助手直接使用你的网络连接学校，适合需要校园网或希望降低服务器请求压力的场景。配对令牌只属于你的账号。</p><div className="assistant-features"><span><ShieldCheck /> 哈希配对令牌</span><span><RefreshCw /> 断线自动续查</span><span><ListChecks /> 完整事件回传</span></div></section><section className="assistant-setup"><div className="assistant-status"><span className={online && !outdated ? "online" : ""} /><div><strong>{outdated ? "助手需要更新" : online ? "本地助手运行中" : status?.enabled ? "已配对，当前离线" : "尚未配对本地助手"}</strong><p>{status?.last_seen_at ? `最近在线 ${T.formatDateTime(status.last_seen_at)}` : "下载个人配对包，解压并运行即可开始"}</p></div></div><label className="field"><span>选择操作系统</span><select className="select" value={platform} onChange={(e) => setPlatform(e.target.value)}><option value="windows-amd64">Windows 64 位</option><option value="macos-arm64">macOS · Apple 芯片</option><option value="macos-amd64">macOS · Intel</option><option value="linux-amd64">Linux · x86_64</option><option value="linux-arm64">Linux · ARM64</option></select></label><button className="button primary full" disabled={downloading || loading} onClick={download}>{downloading ? <Spinner /> : <Download />}{downloading ? "正在生成配对包…" : "下载本地助手"}</button><p className="form-hint">解压后运行，保持窗口开启。配置文件包含私人令牌，请勿分享。</p>{status?.enabled && <button className="button ghost full" onClick={async () => { if (!await confirm({ title: "解绑本地助手？", message: "已下载的配置将立即失效。", confirmText: "解绑", danger: true })) return; try { await api.post("api/course-selection/assistant/revoke"); await load(); toast("本地助手已解绑", "success"); } catch (err) { toast((err as Error).message, "error"); } }}>解绑当前助手</button>}</section></div>;
}
