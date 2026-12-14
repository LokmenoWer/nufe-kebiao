import { useCallback, useEffect, useMemo, useState, type ReactNode } from "react";
import { AlertCircle, Award, Bell, BookOpen, CalendarCheck, Check, Clock3, DoorOpen, Download, GraduationCap, LibraryBig, MapPin, RefreshCw, Search, Star, UserRound, UsersRound } from "lucide-react";
import { api, withQuery } from "../api";
import { EmptyState, Modal, PageHeading, Spinner, Toggle, cx } from "../components/UI";
import { useFeedback } from "../components/Feedback";
import type { Me } from "../types";

type Tab = "exams" | "grades" | "notices" | "rooms" | "lessons" | "program" | "otherExams" | "textbooks" | "classes" | "profile";
type Loader<T> = { data: T | null; loading: boolean; refreshing: boolean; error: string; refresh: () => Promise<void> };

const TABS: { id: Tab; label: string; icon: any }[] = [
  { id: "exams", label: "考试安排", icon: CalendarCheck },
  { id: "grades", label: "成绩中心", icon: GraduationCap },
  { id: "notices", label: "教务通知", icon: Bell },
  { id: "rooms", label: "找自习教室", icon: DoorOpen },
  { id: "lessons", label: "全校开课", icon: Search },
  { id: "program", label: "毕业进度", icon: Award },
  { id: "otherExams", label: "等级考试", icon: Award },
  { id: "textbooks", label: "我的教材", icon: LibraryBig },
  { id: "classes", label: "全校班级课表", icon: UsersRound },
  { id: "profile", label: "学籍卡片", icon: UserRound },
];

function useResource<T>(path: string): Loader<T> {
  const [data, setData] = useState<T | null>(null);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState("");
  const load = useCallback(async (force = false) => {
    force ? setRefreshing(true) : setLoading(true);
    setError("");
    try { setData(await api.get<T>(withQuery(path, { refresh: force ? 1 : null }))); }
    catch (err) { setError((err as Error).message); }
    finally { setLoading(false); setRefreshing(false); }
  }, [path]);
  useEffect(() => { void load(); }, [load]);
  return { data, loading, refreshing, error, refresh: () => load(true) };
}

function Refresh({ loading, onClick, label = "刷新" }: { loading: boolean; onClick: () => void; label?: string }) {
  return <button className="button secondary" onClick={onClick} disabled={loading}>{loading ? <Spinner /> : <RefreshCw />}{label}</button>;
}

function Panel({ loading, error, children }: { loading: boolean; error: string; children: ReactNode }) {
  if (loading) return <div className="academic-loading"><Spinner label="正在读取教务数据" /><span>正在读取教务数据…</span></div>;
  if (error) return <EmptyState icon={<AlertCircle />} title="数据暂时加载失败" text={error} />;
  return <>{children}</>;
}

function formatDateTime(value?: string | null) {
  if (!value) return "时间待定";
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? value : date.toLocaleString("zh-CN", { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" });
}

function SemesterSelect({ me, value, onChange }: { me: Me; value: number; onChange: (value: number) => void }) {
  return <select className="select" value={value} onChange={(event) => onChange(Number(event.target.value))} aria-label="选择学期">
    {me.semesters.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
  </select>;
}

function ExamCards({ items }: { items: any[] }) {
  return <div className="academic-card-list">{items.map((item: any, index: number) => <article className="academic-item" key={`${item.course}-${item.time}-${index}`}><div><span className="tag">{item.type || "考试"}</span><strong>{item.course}</strong><p>{item.time}</p></div><div><p><MapPin />{[item.campus, item.room || item.building].filter(Boolean).join(" · ")}</p>{item.seat_no != null && <p>座位号 {item.seat_no}</p>}<small>{item.status}</small></div></article>)}</div>;
}

function Exams() {
  const resource = useResource<any>("api/exams");
  const [history, setHistory] = useState(false);
  const exams = resource.data?.exams || [];
  const upcoming = exams.filter((item: any) => !item.finished);
  const shown = history ? [...exams].reverse() : upcoming;
  const groups = resource.data?.semester_groups || [];
  const ungrouped = resource.data?.ungrouped_exams || [];
  const hasGrouping = Array.isArray(resource.data?.semester_groups);
  const next = resource.data?.next_exam;
  const days = next?.start_at ? Math.max(0, Math.ceil((new Date(next.start_at).getTime() - Date.now()) / 86_400_000)) : null;
  return <section className="academic-panel">
    <div className="academic-panel-head"><div><h2>考试安排</h2><p>期末考试、补考与座位信息</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div>
    <Panel loading={resource.loading} error={resource.error}>
      {next && <article className="next-exam-card"><span>下一场考试</span><strong>{next.course}</strong><h3>{days === 0 ? "今天考试" : `还有 ${days} 天`}</h3><p><Clock3 />{formatDateTime(next.start_at)} – {next.end_at ? new Date(next.end_at).toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" }) : ""}</p><p><MapPin />{[next.campus, next.room || next.building].filter(Boolean).join(" · ")}{next.seat_no != null && ` · 座位 ${next.seat_no}`}</p></article>}
      <div className="academic-toolbar"><span>共 {resource.data?.count || 0} 条 · 未结束 {resource.data?.upcoming_count || 0} 条</span><div className="segmented"><button className={!history ? "active" : ""} onClick={() => setHistory(false)}>未结束</button><button className={history ? "active" : ""} onClick={() => setHistory(true)}>全部历史</button></div></div>
      {shown.length ? history && hasGrouping ? <div className="exam-semester-groups">
        {groups.map((group: any) => <section className="exam-semester-group" key={group.semester_id}><div className="exam-semester-head"><div><h3>{group.semester_name}</h3><p>{group.start_date} 至 {group.end_date}</p></div><span>{group.exams.length} 场考试</span></div><ExamCards items={[...group.exams].reverse()} /></section>)}
        {ungrouped.length > 0 && <section className="exam-semester-group"><div className="exam-semester-head"><div><h3>未匹配学期</h3><p>考试缺少日期，或日期不在已获取的学期范围内</p></div><span>{ungrouped.length} 场考试</span></div><ExamCards items={[...ungrouped].reverse()} /></section>}
      </div> : <ExamCards items={shown} /> : <EmptyState icon={<CalendarCheck />} title={history ? "暂无考试记录" : "暂无未结束的考试"} text="学校发布后可点击刷新读取。" />}
      <p className="form-hint">考试会合并进已有 ICS 日历订阅；先刷新一次考试数据即可写入日历。</p>
    </Panel>
  </section>;
}

function Grades({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const [selected, setSelected] = useState<any>(null);
  const [process, setProcess] = useState<any>(null);
  const resource = useResource<any>(withQuery("api/grades", { semester_id: semester }));
  const trend = useResource<any>("api/grades/trend");
  const { toast } = useFeedback();
  const exportCsv = () => {
    const rows = resource.data?.grades || [];
    const escape = (value: any) => `"${String(value ?? "").replaceAll('"', '""')}"`;
    const csv = ["课程代码,课程名称,教学班,学分,成绩,绩点,是否通过,课程属性", ...rows.map((x: any) => [x.course_code, x.course_name, x.lesson_code, x.credits, x.grade, x.grade_point, x.passed ? "通过" : "未通过", x.course_property].map(escape).join(","))].join("\r\n");
    const url = URL.createObjectURL(new Blob(["\ufeff", csv], { type: "text/csv;charset=utf-8" }));
    const link = document.createElement("a"); link.href = url; link.download = `成绩-${semester}.csv`; link.click(); URL.revokeObjectURL(url);
  };
  const openProcess = async (grade: any) => {
    setSelected(grade); setProcess(null);
    try { setProcess(await api.get(withQuery("api/grades/process", { lesson_id: grade.process_lesson_id, grade_type_id: grade.process_grade_type_id }))); }
    catch (err) { toast((err as Error).message, "error"); }
  };
  const stats = resource.data?.stats;
  return <section className="academic-panel">
    <div className="academic-panel-head"><div><h2>成绩中心</h2><p>按学期查看成绩、学分和绩点</p></div><div className="button-row"><button className="button secondary" onClick={exportCsv} disabled={!resource.data?.grades?.length}><Download />导出 CSV</button><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div></div>
    <div className="academic-toolbar"><SemesterSelect me={me} value={semester} onChange={setSemester} /><span>{resource.data?.cached ? "已使用加密缓存" : "已从教务更新"}</span></div>
    <Panel loading={resource.loading} error={resource.error}>
      {stats && <div className="metric-grid"><Metric label="已发布" value={stats.published} suffix="门" /><Metric label="获得学分" value={stats.passed_credits} /><Metric label="学分绩点" value={stats.weighted_grade_point ?? "—"} /><Metric label="未通过" value={stats.failed_count} suffix="门" /></div>}
      <div className="table-scroll"><table className="data-table"><thead><tr><th>课程</th><th>学分</th><th>成绩</th><th>绩点</th><th>状态</th><th>明细</th></tr></thead><tbody>{(resource.data?.grades || []).map((item: any) => <tr key={item.id}><td><strong>{item.course_name}{item.minor_course_name && <small>{item.minor_course_name}</small>}</strong><code>{item.course_code} · {item.lesson_code}</code></td><td>{item.credits}</td><td className={item.passed ? "success-text" : "danger-text"}>{item.published ? item.grade : "未发布"}</td><td>{item.grade_point ?? "—"}</td><td>{item.passed ? "通过" : "未通过"}</td><td>{item.process_available ? <button className="button tertiary" onClick={() => openProcess(item)}>查看</button> : "—"}</td></tr>)}</tbody></table></div>
      <p className="form-hint">{stats?.calculation_note}</p>
      <div className="subsection-head"><div><h3>学期趋势</h3><p>趋势来自已同步学期；刷新会逐学期读取成绩</p></div><Refresh loading={trend.refreshing} onClick={trend.refresh} label="同步趋势" /></div>
      <div className="trend-list">{(trend.data?.trend || []).map((item: any) => <div key={item.semester_id}><span>{item.semester_name}</span><i><b style={{ width: `${Math.min(100, (item.weighted_grade_point || 0) / 5 * 100)}%` }} /></i><strong>{item.weighted_grade_point ?? "—"}</strong><small>{item.passed_credits} 学分</small></div>)}</div>
    </Panel>
    {selected && <Modal title={`${selected.course_name} · 成绩明细`} onClose={() => setSelected(null)} wide>{!process ? <div className="academic-loading"><Spinner /></div> : <><p>{process.lesson}</p><div className="table-scroll"><table className="data-table"><thead><tr>{process.titles.map((x: string) => <th key={x}>{x}</th>)}</tr></thead><tbody>{process.rows.map((row: string[], i: number) => <tr key={i}>{row.map((cell, j) => <td key={j}>{cell || "—"}</td>)}</tr>)}</tbody></table></div></>}</Modal>}
  </section>;
}

function Metric({ label, value, suffix }: { label: string; value: any; suffix?: string }) {
  return <article className="metric-card"><span>{label}</span><strong>{value}<small>{suffix}</small></strong></article>;
}

function Notices() {
  const resource = useResource<any>("api/notices");
  const [selected, setSelected] = useState<any>(null);
  const { toast } = useFeedback();
  const open = async (item: any) => {
    setSelected(item);
    if (item.kind === "notice" && !item.read) {
      try { await api.post(`api/notices/${item.id}/read`); item.read = true; }
      catch (err) { toast((err as Error).message, "error"); }
    }
  };
  const items = resource.data?.notices || [];
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>教务通知</h2><p>公告、待办消息与学校详情链接</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><Panel loading={resource.loading} error={resource.error}>
    <div className="academic-toolbar"><span>未读 {resource.data?.unread || 0} 条</span><span>新公告可通过邮件提醒</span></div>
    {items.length ? <div className="notice-list">{items.map((item: any) => <button key={`${item.kind}-${item.id}`} className={cx("notice-item", !item.read && "unread")} onClick={() => open(item)}><span className="notice-dot" /><div><strong>{item.title}</strong><p>{item.content}</p><small>{item.send_time || "教务通知"}</small></div></button>)}</div> : <EmptyState icon={<Bell />} title="暂无教务通知" text="新公告出现后可在本页刷新。" />}
  </Panel>{selected && <Modal title={selected.title} onClose={() => setSelected(null)}><p className="modal-subtitle">{selected.send_time}</p><div className="notice-content">{selected.content}</div>{selected.info_url && String(selected.info_url).startsWith("/") && <a className="button primary" href={`https://jwxt.nufe.edu.cn${selected.info_url}`} target="_blank" rel="noreferrer">前往教务办理</a>}</Modal>}</section>;
}

function Rooms() {
  const options = useResource<any>("api/rooms/options");
  const today = new Date().toLocaleDateString("en-CA");
  const [date, setDate] = useState(today);
  const [campus, setCampus] = useState(2);
  const [units, setUnits] = useState<number[]>([1, 2]);
  const [weeks, setWeeks] = useState<number[]>([1]);
  const [weekdays, setWeekdays] = useState<number[]>([1]);
  const [mode, setMode] = useState<"date" | "week" | "time">("date");
  const [start, setStart] = useState("08:00");
  const [end, setEnd] = useState("10:00");
  const [seats, setSeats] = useState(0);
  const [type, setType] = useState<number | null>(null);
  const [result, setResult] = useState<any>(null);
  const [loading, setLoading] = useState(false);
  const { toast } = useFeedback();
  const toggle = (values: number[], value: number, setter: (v: number[]) => void) => setter(values.includes(value) ? values.filter((x) => x !== value) : [...values, value]);
  const search = async () => {
    setLoading(true);
    try { setResult(await api.post("api/rooms/free", { date, units: mode !== "time" ? units : [], weeks: mode === "week" ? weeks : [], weekdays: mode === "week" ? weekdays : [], start_time: mode === "time" ? start : null, end_time: mode === "time" ? end : null, campus_id: campus, min_seats: seats, room_type: type })); }
    catch (err) { toast((err as Error).message, "error"); }
    finally { setLoading(false); }
  };
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>找自习教室</h2><p>查询只读取排课占用，不创建教室预约</p></div>{result && <span className="result-count">找到 {result.count} 间</span>}</div>
    <Panel loading={options.loading} error={options.error}><div className="room-search">
      <div className="segmented"><button className={mode === "date" ? "active" : ""} onClick={() => setMode("date")}>按日期节次</button><button className={mode === "week" ? "active" : ""} onClick={() => setMode("week")}>按周次星期</button><button className={mode === "time" ? "active" : ""} onClick={() => setMode("time")}>按具体钟点</button></div>
      <div className="form-grid"><label className="field"><span>校区</span><select className="select" value={campus} onChange={(e) => setCampus(Number(e.target.value))}>{(options.data?.campuses || []).map((x: any) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>{mode !== "week" && <label className="field"><span>日期</span><input className="input" type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>}<label className="field"><span>最少座位</span><input className="input" type="number" min={0} value={seats} onChange={(e) => setSeats(Number(e.target.value))} /></label><label className="field"><span>教室类型</span><select className="select" value={type ?? ""} onChange={(e) => setType(e.target.value ? Number(e.target.value) : null)}><option value="">全部类型</option>{(options.data?.room_types || []).map((x: any) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label></div>
      {mode !== "time" && <ChoiceGroup label="节次" values={(options.data?.units || []).map((x: any) => Number(x.value))} selected={units} onToggle={(x) => toggle(units, x, setUnits)} labels={Object.fromEntries((options.data?.units || []).map((x: any) => [Number(x.value), `${x.name} · ${x.time}`]))} />}
      {mode === "week" && <><ChoiceGroup label="周次" values={Array.from({ length: 20 }, (_, i) => i + 1)} selected={weeks} onToggle={(x) => toggle(weeks, x, setWeeks)} /><ChoiceGroup label="星期" values={[1, 2, 3, 4, 5, 6, 7]} selected={weekdays} onToggle={(x) => toggle(weekdays, x, setWeekdays)} labels={{ 1: "周一", 2: "周二", 3: "周三", 4: "周四", 5: "周五", 6: "周六", 7: "周日" }} /></>}
      {mode === "time" && <div className="form-grid"><label className="field"><span>开始时间</span><input className="input" type="time" value={start} onChange={(e) => setStart(e.target.value)} /></label><label className="field"><span>结束时间</span><input className="input" type="time" value={end} onChange={(e) => setEnd(e.target.value)} /></label></div>}
      <button className="button primary" onClick={search} disabled={loading}>{loading ? <Spinner /> : <Search />}查询空闲教室</button>
    </div></Panel>
    {result && <div className="room-results">{(result.rooms || []).map((room: any) => <article key={room.id}><div><strong>{room.name}</strong><p>{room.campus} · {room.building} · {room.floor} 层</p></div><span>{room.type || "教室"}</span><strong>{room.seats} 座</strong>{room.remark && <small>{room.remark}</small>}</article>)}</div>}
  </section>;
}

function ChoiceGroup({ label, values, selected, onToggle, labels = {} }: { label: string; values: number[]; selected: number[]; onToggle: (value: number) => void; labels?: Record<number, string> }) {
  return <fieldset className="choice-group"><legend>{label}</legend><div>{values.map((value) => <button type="button" key={value} className={selected.includes(value) ? "selected" : ""} onClick={() => onToggle(value)}>{labels[value] || value}</button>)}</div></fieldset>;
}

function Lessons({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const [input, setInput] = useState("");
  const [query, setQuery] = useState("");
  const [available, setAvailable] = useState(false);
  const [noConflict, setNoConflict] = useState(false);
  const path = withQuery("api/lessons", { semester_id: semester, q: query, available_only: available ? 1 : null, no_conflict: noConflict ? 1 : null });
  const resource = useResource<any>(path);
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>全校开课查询</h2><p>搜索课程、教师、教学班，并检查与本人课表的冲突</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div>
    <div className="academic-toolbar wrap"><SemesterSelect me={me} value={semester} onChange={setSemester} /><form className="search-form" onSubmit={(e) => { e.preventDefault(); setQuery(input.trim()); }}><input className="input" value={input} onChange={(e) => setInput(e.target.value)} placeholder="课程名 / 代码 / 教师 / 班级" /><button className="button primary"><Search />搜索</button></form></div>
    <div className="filter-row"><Toggle checked={available} onChange={setAvailable} label="只看有余量" /><Toggle checked={noConflict} onChange={setNoConflict} label="排除课表冲突" /><span>{resource.data?.count || 0} 个教学班</span></div>
    <Panel loading={resource.loading} error={resource.error}><div className="academic-card-list">{(resource.data?.lessons || []).map((item: any) => <article className="lesson-result" key={item.id}><div className="lesson-result-title"><strong>{item.course_name}</strong><code>{item.code}</code><span className={item.remaining > 0 ? "success-text" : "danger-text"}>{item.remaining == null ? "人数待定" : `余量 ${item.remaining}`}</span></div><p>{item.schedule || "排课待定"}</p><div className="lesson-meta"><span>{item.department}</span><span>{item.teachers.join("、")}</span><span>{item.credits} 学分</span><span>{item.exam_mode}</span></div>{item.has_conflict && <p className="conflict-note">与本人课表冲突：{item.conflicts.join("、")}</p>}</article>)}</div></Panel>
  </section>;
}

const PROGRAM_STATUS: Record<string, { id: string; label: string }> = {
  PASSED: { id: "passed", label: "已完成" },
  TAKING: { id: "taking", label: "在修" },
  FAILED: { id: "failed", label: "未通过" },
  UNREPAIRED: { id: "unrepaired", label: "未修" },
  RECOGNIZED: { id: "recognized", label: "已认定" },
  SKIP: { id: "recognized", label: "免修" },
  EXEMPT: { id: "recognized", label: "免修" },
};

function programStatus(course: any) {
  const code = course.final_result || course.result || course.system_result || "";
  return PROGRAM_STATUS[code] || { id: "pending", label: "状态待确认" };
}

function programTerm(term: unknown) {
  if (!term) return "未指定";
  const labels = String(term).split(",").map((part) => {
    const match = /^TERM_(\d+)$/i.exec(part.trim());
    return match ? `第 ${Number(match[1])} 学期` : "学期待确认";
  });
  return [...new Set(labels)].join("、");
}

function programSummary(data: any) {
  const summary = { ...(data?.summary || {}) };
  const courses = (data?.modules || []).flatMap((module: any) => module.courses || []);
  const taking = courses.filter((course: any) => programStatus(course).id === "taking");
  const reported = [summary.inCredits, summary.takingCredits].find((value) => typeof value === "number" && value > 0);
  summary.inCredits = reported ?? (taking.length ? taking.reduce((total: number, course: any) => total + (Number(course.credits) || 0), 0) : summary.inCredits);
  summary.inProgressCount = taking.length;
  return summary;
}

function Program() {
  const resource = useResource<any>("api/program-completion");
  const [filter, setFilter] = useState("all");
  const summary = programSummary(resource.data);
  const modules = resource.data?.modules || [];
  const courses = modules.flatMap((module: any) => module.courses || []);
  const filters = [
    { id: "all", label: "全部" },
    { id: "passed", label: "已完成" },
    { id: "taking", label: "在修" },
    { id: "failed", label: "未通过" },
    { id: "unrepaired", label: "未修" },
  ].map((item) => ({ ...item, count: item.id === "all" ? courses.length : courses.filter((course: any) => programStatus(course).id === item.id).length }));
  const visibleModules = modules.map((module: any) => ({
    ...module,
    visibleCourses: (module.courses || []).filter((course: any) => filter === "all" || programStatus(course).id === filter),
  })).filter((module: any) => module.visibleCourses.length > 0);
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>毕业进度</h2><p>{resource.data?.note}</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><Panel loading={resource.loading} error={resource.error}>
    <div className="metric-grid"><Metric label="已完成学分" value={summary.passedCredits ?? "—"} /><Metric label="未通过学分" value={summary.failedCredits ?? "—"} /><Metric label={`在修学分${summary.inProgressCount ? `（${summary.inProgressCount} 门）` : ""}`} value={summary.inCredits ?? summary.takingCredits ?? "—"} /><Metric label="认定学分" value={summary.recognizedCredits ?? "—"} /></div>
    <div className="program-status-filters" aria-label="按课程状态筛选">{filters.map((item) => <button key={item.id} className={filter === item.id ? "active" : ""} aria-pressed={filter === item.id} onClick={() => setFilter(item.id)}><span>{item.label}</span><strong>{item.count}</strong><small>门</small></button>)}</div>
    <div className="program-layout"><div><h3>培养方案模块</h3>{visibleModules.map((module: any, i: number) => <details className="program-module" key={`${module.name}-${i}`}><summary><strong>{module.name || `模块 ${i + 1}`}</strong><span>{filter === "all" ? `${module.courses.length} 门` : `${module.visibleCourses.length} / ${module.courses.length} 门`}</span></summary><div>{module.visibleCourses.map((course: any, j: number) => { const status = programStatus(course); return <article className={`program-course ${status.id}`} key={`${course.code}-${j}`}>
      <div className="program-course-head"><div><strong>{course.name}</strong><code>{course.code}</code></div><span className={`program-status ${status.id}`}>{status.label}</span></div>
      <div className="program-course-meta"><span><small>学分</small>{course.credits ?? "—"}</span><span><small>成绩</small>{course.grade ?? "未出成绩"}</span><span><small>建议修读</small>{programTerm(course.term)}</span></div>
      {course.substitutes.length > 0 && <p>可替代课程：{course.substitutes.map((x: any) => x.name).join("、")}</p>}
    </article>; })}</div></details>)}{visibleModules.length === 0 && <EmptyState icon={<Check />} title="此状态下暂无课程" text="切换到其他状态查看。" />}</div><div><h3>学校未完成清单</h3><p className="program-incomplete-note">包含学校检查为未修、在修或未通过的课程。</p>{resource.data?.incomplete ? <IncompleteModule module={resource.data.incomplete} /> : <EmptyState icon={<Check />} title="暂无未完成清单" text="以学校系统检查为准。" />}</div></div>
  </Panel></section>;
}

function IncompleteModule({ module }: { module: any }) {
  return <div className="incomplete-module"><div className="incomplete-title"><strong>{module.name || "全部模块"}</strong><span>{module.failed_credits ?? 0} 学分</span></div>{(module.courses || []).map((course: any, i: number) => <p key={`${course.code}-${i}`}><code>{course.code}</code>{course.name}<span>{course.credits} 学分</span></p>)}{(module.children || []).map((child: any, i: number) => <IncompleteModule key={`${child.name}-${i}`} module={child} />)}</div>;
}

function OtherExams() {
  const resource = useResource<any>("api/other-exams");
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>等级考试</h2><p>CET 等考试报名、准考证、考场与成绩</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><Panel loading={resource.loading} error={resource.error}>
    <RecordSection title="报名事项" rows={resource.data?.signups || []} /><RecordSection title="考试安排" rows={resource.data?.arrangements || []} /><RecordSection title="历史成绩" rows={resource.data?.scores || []} />
  </Panel></section>;
}

const RECORD_LABELS: Record<string, string> = { semester: "学期", subject: "科目", exam_time: "考试时间", place: "考试地点", admission_no: "准考证号", score: "成绩", passed: "是否通过", certificate_no: "证书编号", fee: "考试费用", fee_type: "费用类型", amount: "金额" };
function RecordSection({ title, rows }: { title: string; rows: any[] }) {
  return <section className="record-section"><h3>{title}<span>{rows.length}</span></h3>{rows.length ? <div className="academic-card-list">{rows.map((row, i) => <article className="record-card" key={i}>{Object.entries(row).filter(([, value]) => value !== "").map(([key, value]) => <div key={key}><span>{RECORD_LABELS[key] || key}</span><strong>{String(value)}</strong></div>)}</article>)}</div> : <p className="muted-text">暂无数据</p>}</section>;
}

function Textbooks({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const resource = useResource<any>(withQuery("api/textbooks", { semester_id: semester }));
  const { toast } = useFeedback();
  const copy = async (isbn: string) => { try { await navigator.clipboard.writeText(isbn); toast("ISBN 已复制", "success"); } catch { toast("复制失败，请手动选择", "error"); } };
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>我的教材</h2><p>教材信息、ISBN 和领书状态</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><div className="academic-toolbar"><SemesterSelect me={me} value={semester} onChange={setSemester} /><span>{resource.data?.count || 0} 本</span></div><Panel loading={resource.loading} error={resource.error}><div className="book-grid">{(resource.data?.textbooks || []).map((book: any, i: number) => <article className="book-card" key={`${book.isbn}-${i}`}><BookOpen /><h3>{book.name}</h3><p>{book.author}</p><dl><div><dt>ISBN</dt><dd>{book.isbn}</dd></div><div><dt>出版社</dt><dd>{book.publisher}</dd></div><div><dt>版次</dt><dd>{book.edition} · {book.published}</dd></div><div><dt>类型</dt><dd>{book.type}</dd></div><div><dt>数量</dt><dd>选 {book.count ?? "—"} · 领 {book.received_count ?? "—"}</dd></div></dl>{book.isbn && <button className="button secondary" onClick={() => copy(book.isbn)}>复制 ISBN</button>}</article>)}</div>{resource.data?.count === 0 && <EmptyState icon={<LibraryBig />} title="本学期暂无教材记录" text="可切换其他学期查看。" />}</Panel></section>;
}

function Classes({ me }: { me: Me }) {
  const [grade, setGrade] = useState(String(new Date().getFullYear() - 2));
  const [input, setInput] = useState(grade);
  const [selected, setSelected] = useState<number | null>(null);
  const [favorites, setFavorites] = useState<number[]>(() => { try { return JSON.parse(localStorage.getItem("kb_class_favorites") || "[]"); } catch { return []; } });
  const [comparison, setComparison] = useState<string[]>([]);
  const resource = useResource<any>(withQuery("api/adminclasses", { grade }));
  const { toast } = useFeedback();
  const toggleFavorite = (id: number) => {
    let next = favorites.includes(id) ? favorites.filter((x) => x !== id) : [...favorites, id];
    if (next.length > 4) return toast("最多收藏 4 个班级", "info");
    setFavorites(next); localStorage.setItem("kb_class_favorites", JSON.stringify(next));
  };
  const compare = async () => {
    if (favorites.length < 2) return toast("先收藏至少两个班级", "info");
    try {
      const data = await Promise.all(favorites.map((id) => api.get<any>(withQuery(`api/adminclasses/${id}/timetable`, { semester_id: me.current_semester_id }))));
      const week = data[0]?.current_week || 1;
      setComparison(commonFreeSlots(data, week));
    } catch (err) { toast((err as Error).message, "error"); }
  };
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>全校行政班课表</h2><p>搜索其他院系和年级，收藏班级或比较共同空档</p></div><button className="button secondary" onClick={compare}><UsersRound />比较收藏班级</button></div>
    <div className="academic-toolbar"><form className="search-form" onSubmit={(e) => { e.preventDefault(); setGrade(input); }}><input className="input" inputMode="numeric" maxLength={4} value={input} onChange={(e) => setInput(e.target.value)} placeholder="年级，如 2024" /><button className="button primary"><Search />搜索班级</button></form><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div>
    <Panel loading={resource.loading} error={resource.error}><div className="class-browser"><div className="class-list">{(resource.data?.adminclasses || []).map((item: any) => <div key={item.id} className={cx("class-list-item", selected === item.id && "active")}><button onClick={() => setSelected(item.id)}><strong>{item.name}</strong><code>{item.code}</code><span>{item.grade} 级 · {item.student_count} 人</span></button><button className={favorites.includes(item.id) ? "favorite active" : "favorite"} aria-label={favorites.includes(item.id) ? "取消收藏" : "收藏班级"} onClick={() => toggleFavorite(item.id)}><Star /></button></div>)}</div><div className="class-schedule">{selected ? <ClassTimetable me={me} id={selected} favorite={favorites.includes(selected)} onFavorite={() => toggleFavorite(selected)} /> : <EmptyState icon={<UsersRound />} title="选择一个行政班" text="左侧选择班级后显示周课表。" />}</div></div></Panel>
    {comparison.length > 0 && <div className="comparison-result"><h3>收藏班级的共同空档</h3>{comparison.map((x) => <p key={x}>{x}</p>)}</div>}
  </section>;
}

function commonFreeSlots(data: any[], week: number) {
  const weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"];
  const result = [];
  for (let day = 1; day <= 7; day++) {
    const free = [];
    for (let unit = 1; unit <= 12; unit++) {
      const occupied = data.some((table) => (table.activities || []).some((a: any) => a.weekday === day && a.weekIndexes.includes(week) && a.startUnit <= unit && a.endUnit >= unit));
      if (!occupied) free.push(unit);
    }
    if (free.length) result.push(`第 ${week} 周 ${weekdays[day - 1]}：第 ${free.join("、")} 节`);
  }
  return result;
}

function ClassTimetable({ me, id, favorite, onFavorite }: { me: Me; id: number; favorite: boolean; onFavorite: () => void }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const resource = useResource<any>(withQuery(`api/adminclasses/${id}/timetable`, { semester_id: semester }));
  const [week, setWeek] = useState(1);
  useEffect(() => { if (resource.data?.current_week) setWeek(resource.data.current_week); }, [resource.data?.current_week]);
  const activities = (resource.data?.activities || []).filter((x: any) => x.weekIndexes.includes(week));
  return <Panel loading={resource.loading} error={resource.error}><div className="class-schedule-head"><div><h3>{resource.data?.adminclass?.name || "班级课表"}</h3><p>{resource.data?.adminclass?.code} · {resource.data?.count || 0} 个教学班</p></div><button className={favorite ? "button primary" : "button secondary"} onClick={onFavorite}><Star />{favorite ? "已收藏" : "收藏"}</button></div><div className="academic-toolbar wrap"><SemesterSelect me={me} value={semester} onChange={setSemester} /><select className="select" value={week} onChange={(e) => setWeek(Number(e.target.value))}>{(resource.data?.week_indices || []).map((x: number) => <option key={x} value={x}>第 {x} 周</option>)}</select><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><div className="class-week-list">{[1, 2, 3, 4, 5, 6, 7].map((day) => { const rows = activities.filter((x: any) => x.weekday === day).sort((a: any, b: any) => a.startUnit - b.startUnit); return <section key={day}><h4>{["周一", "周二", "周三", "周四", "周五", "周六", "周日"][day - 1]}</h4>{rows.length ? rows.map((item: any, i: number) => <article key={`${item.lesson_id}-${i}`}><span>第 {item.startUnit}–{item.endUnit} 节<small>{item.startTime}–{item.endTime}</small></span><strong>{item.courseName}</strong><p>{item.campus} {item.room} · {item.teachers.join("、")}</p></article>) : <p className="muted-text">无课</p>}</section>; })}</div></Panel>;
}

function Profile({ me }: { me: Me }) {
  const resource = useResource<any>("api/student-info");
  const fields = resource.data?.fields || {};
  return <section className="academic-panel"><div className="academic-panel-head"><div><h2>学籍卡片</h2><p>用于核对当前学校账号身份</p></div><Refresh loading={resource.refreshing} onClick={resource.refresh} /></div><Panel loading={resource.loading} error={resource.error}><article className="profile-card">{resource.data?.has_avatar && <img src="api/student/avatar" alt="学校学籍头像" />}<div><h3>{fields["姓名"] || me.name}</h3><p>{fields["学号"] || me.student_id}</p><dl>{Object.entries(fields).filter(([key]) => key !== "姓名" && key !== "学号").map(([key, value]) => <div key={key}><dt>{key}</dt><dd>{String(value)}</dd></div>)}</dl></div></article></Panel></section>;
}

export function Academic({ me }: { me: Me }) {
  const [tab, setTab] = useState<Tab>("exams");
  const content = useMemo(() => {
    switch (tab) {
      case "exams": return <Exams />;
      case "grades": return <Grades me={me} />;
      case "notices": return <Notices />;
      case "rooms": return <Rooms />;
      case "lessons": return <Lessons me={me} />;
      case "program": return <Program />;
      case "otherExams": return <OtherExams />;
      case "textbooks": return <Textbooks me={me} />;
      case "classes": return <Classes me={me} />;
      case "profile": return <Profile me={me} />;
    }
  }, [tab, me]);
  return <div className="academic-page"><PageHeading eyebrow="NUFE · ACADEMIC HUB" title="学习助手" description="把课表、考试、成绩、通知和学业进度放在同一个工作台。" /><div className="academic-layout"><nav className="academic-nav" aria-label="学习助手功能">{TABS.map(({ id, label, icon: Icon }) => <button key={id} className={tab === id ? "active" : ""} onClick={() => setTab(id)}><Icon /><span>{label}</span></button>)}</nav>{content}</div></div>;
}
