import { useCallback, useEffect, useState } from "react";
import { BellRing, CalendarDays, Check, ChevronRight, Copy, Download, ExternalLink, Link2, Mail, Plus, RefreshCw, ShieldCheck, Smartphone, Trash2, Wifi } from "lucide-react";
import { api } from "../api";
import { useFeedback } from "../components/Feedback";
import { PageHeading, Spinner, Toggle, cx } from "../components/UI";
import { VpnPanel } from "../components/VpnPanel";
import * as T from "../lib/time.js";
import type { MailSettings, Me } from "../types";

export type ConnectionTab = "calendar" | "email" | "widget" | "android" | "vpn";
const TABS = [
  ["calendar", "日历订阅", "同步到系统日历", CalendarDays],
  ["email", "邮件通知", "变动与异常提醒", Mail],
  ["widget", "iOS 小组件", "桌面与锁屏课表", Smartphone],
  ["android", "安卓 App", "配对与设备管理", Smartphone],
  ["vpn", "学校 VPN", "内网访问通道", Wifi],
] as const;

export function Connections({ me, onMeChange, initialTab = "calendar" }: { me: Me; onMeChange: (me: Me) => void; initialTab?: ConnectionTab }) {
  const [tab, setTab] = useState<ConnectionTab>(initialTab);
  useEffect(() => setTab(initialTab), [initialTab]);
  return <div className="connections-page"><PageHeading eyebrow="CONNECTED CAMPUS" title="让课表，去更多地方" description="日历、邮箱、手机桌面。选择适合你的方式，保持同步。" /><div className="connections-layout"><nav className="connection-nav" aria-label="同步与订阅">{TABS.map(([value, label, description, Icon]) => <button key={value} className={tab === value ? "active" : ""} onClick={() => setTab(value)}><Icon /><span><strong>{label}</strong><small>{description}</small></span><ChevronRight /></button>)}</nav><div className="connection-content">{tab === "calendar" && <CalendarPanel me={me} onMeChange={onMeChange} />}{tab === "email" && <EmailPanel me={me} onMeChange={onMeChange} />}{tab === "widget" && <WidgetPanel me={me} onMeChange={onMeChange} />}{tab === "android" && <AndroidPanel me={me} onMeChange={onMeChange} />}{tab === "vpn" && <VpnPanel me={me} onMeChange={onMeChange} autoOpen />}</div></div></div>;
}

async function copyText(text: string) { await navigator.clipboard.writeText(text); }

function CalendarPanel({ me, onMeChange }: { me: Me; onMeChange: (me: Me) => void }) {
  const [alarm, setAlarm] = useState(() => { try { return localStorage.getItem("kebiao.icsAlarm") || "0"; } catch { return "0"; } });
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");
  const { toast, confirm } = useFeedback();
  const url = me.ics_url ? `${me.ics_url}${alarm !== "0" ? `${me.ics_url.includes("?") ? "&" : "?"}alarm=${alarm}` : ""}` : "";
  const rotate = async () => {
    if (me.ics_url && !await confirm({ title: "重新生成订阅链接？", message: "生成后旧链接将立即失效，已添加订阅的日历客户端需手动更换为新链接。", confirmText: "重新生成" })) return;
    setBusy(true);
    try { const result = await api.post<any>("api/ics/rotate"); onMeChange({ ...me, ics_url: result.ics_url }); setNotice(me.ics_url ? "新链接已生成，旧链接已失效。" : "链接已生成，复制后在日历 App 中添加订阅。"); toast("日历订阅链接已生成", "success"); }
    catch (err) { toast((err as Error).message, "error"); }
    finally { setBusy(false); }
  };
  const disable = async () => {
    if (!await confirm({ title: "停用日历订阅？", message: "当前订阅链接会立即失效。", confirmText: "停用", danger: true })) return;
    try { await api.post("api/ics/disable"); onMeChange({ ...me, ics_url: null }); setNotice("订阅已停用。"); }
    catch (err) { toast((err as Error).message, "error"); }
  };
  return <section className="connection-panel"><div className="connection-panel-head"><span className="connection-icon"><CalendarDays /></span><div><h2>日历订阅</h2><p>把课程写进你已经在用的日历</p></div><span className={`status-pill ${me.ics_url ? "ok" : ""}`}><i />{me.ics_url ? "已开启" : "未开启"}</span></div><div className="connection-hero calendar-hero"><div className="calendar-sheet"><span>{new Date().toLocaleString("zh-CN", { month: "long" })}</span><strong>{new Date().getDate()}</strong><i>今日课程，一目了然</i></div><div><h3>一次订阅，持续更新</h3><p>支持 iOS / macOS 日历、Google 日历、Outlook，以及安卓上的 ICSx⁵。课程变化会随日历客户端自动同步。</p><div><span><Check /> 无需手动录入</span><span><Check /> 支持课前提醒</span></div></div></div><label className="field inline-field"><span>上课提醒</span><select className="select" value={alarm} onChange={(e) => { setAlarm(e.target.value); try { localStorage.setItem("kebiao.icsAlarm", e.target.value); } catch { /* optional */ } }}><option value="0">不提醒</option>{[5, 10, 15, 20, 30].map((value) => <option key={value} value={value}>提前 {value} 分钟</option>)}</select></label><div className="secret-link"><Link2 /><input value={url} readOnly placeholder="尚未生成订阅链接" aria-label="日历订阅链接" /><button className="button secondary" disabled={!url} onClick={async () => { try { await copyText(url); toast("订阅链接已复制", "success"); } catch { toast("复制失败，请手动选择链接复制", "error"); } }}><Copy /> 复制</button></div><p className="form-hint"><ShieldCheck /> 订阅链接本身就是访问凭证，请勿公开分享。如不慎泄露，请立即重新生成。</p>{notice && <p className="form-notice">{notice}</p>}<div className="button-row"><button className="button primary" disabled={busy} onClick={rotate}>{busy ? <Spinner /> : <RefreshCw />}{me.ics_url ? "重新生成链接" : "生成订阅链接"}</button>{me.ics_url && <button className="button ghost" onClick={disable}>停用订阅</button>}</div><details className="connection-help"><summary>如何添加到系统日历？</summary><ol><li>复制上方订阅链接。</li><li>iOS / macOS：打开日历，选择“添加日历订阅”；Google 日历：选择“通过网址添加”；Outlook：选择“从 Web 添加”。</li><li>安卓可安装开源应用 ICSx⁵，粘贴链接后即可同步至系统日历。</li><li>iOS 日历订阅可能忽略课前提醒，iPhone 更推荐使用 Scriptable 小组件的本地提醒。</li></ol></details></section>;
}

function EmailPanel({ me, onMeChange }: { me: Me; onMeChange: (me: Me) => void }) {
  const [mail, setMail] = useState<MailSettings>(me.mail || {});
  const [email, setEmail] = useState(me.mail?.pending_email || "");
  const [code, setCode] = useState("");
  const [codeVisible, setCodeVisible] = useState(Boolean(me.mail?.pending_email));
  const [busy, setBusy] = useState(false);
  const [cooldown, setCooldown] = useState(0);
  const [notice, setNotice] = useState("");
  const { toast, confirm } = useFeedback();
  useEffect(() => { if (cooldown <= 0) return; const timer = window.setInterval(() => setCooldown((value) => Math.max(0, value - 1)), 1000); return () => window.clearInterval(timer); }, [cooldown]);
  const apply = (next: MailSettings) => { setMail(next); onMeChange({ ...me, mail: next }); };
  if (!mail.available) return <section className="connection-panel"><div className="connection-panel-head"><span className="connection-icon"><Mail /></span><div><h2>邮件通知</h2><p>当前服务器未配置邮件服务</p></div></div><div className="unavailable-state"><BellRing /><h3>此部署暂未开放邮件通知</h3><p>服务器管理员配置 SMTP 后，这里就可以绑定邮箱。课表与日历订阅不受影响。</p></div></section>;
  const send = async () => {
    if (!/^\S+@\S+\.\S+$/.test(email)) return setNotice("请输入正确的邮箱地址");
    setBusy(true); setNotice("");
    try { const result = await api.post<any>("api/email/start", { email }); setCodeVisible(true); setCode(""); setNotice(`验证码已发送至 ${result.pending_email}（10 分钟内有效），请检查收件箱与垃圾邮件。`); setCooldown(result.retry_after || 60); }
    catch (err) { setNotice((err as Error).message); }
    finally { setBusy(false); }
  };
  const verify = async () => {
    if (!/^\d{6}$/.test(code)) return setNotice("请输入邮件中的 6 位数字验证码");
    setBusy(true);
    try { const next = await api.post<MailSettings>("api/email/verify", { code }); apply(next); setCodeVisible(false); setEmail(""); setNotice(""); toast("邮箱已绑定", "success"); }
    catch (err) { setNotice((err as Error).message); }
    finally { setBusy(false); }
  };
  const prefs = async (key: "notify_status" | "notify_changes", value: boolean) => {
    const next = { ...mail, [key]: value }; setMail(next);
    try { apply(await api.post<MailSettings>("api/email/prefs", { notify_status: next.notify_status, notify_changes: next.notify_changes })); toast("提醒设置已保存", "success"); }
    catch (err) { setMail(mail); toast((err as Error).message, "error"); }
  };
  return <section className="connection-panel"><div className="connection-panel-head"><span className="connection-icon"><BellRing /></span><div><h2>邮件通知</h2><p>重要的课表变化，不错过</p></div>{mail.email && <span className="status-pill ok"><i />已绑定</span>}</div><p className="panel-intro">即使未打开网页，也能在后台同步暂停或课表发生变动时收到邮件。邮箱地址加密存储，仅用于这两类通知。</p>{!mail.email ? <div className="email-form"><label className="field"><span>通知邮箱</span><input type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="you@example.com" autoComplete="email" /></label><button className="button primary" disabled={busy || cooldown > 0} onClick={send}>{busy ? <Spinner /> : <Mail />}{cooldown > 0 ? `${cooldown} 秒后重发` : "发送验证码"}</button>{codeVisible && <div className="email-verify"><label className="field"><span>6 位验证码</span><input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" autoComplete="one-time-code" maxLength={6} placeholder="查看你的收件箱" autoFocus /></label><button className="button primary" disabled={busy} onClick={verify}>验证并绑定</button></div>}</div> : <div className="email-bound"><div className="bound-address"><span><Mail /></span><div><small>通知发送到</small><strong>{mail.email}</strong></div></div><Toggle checked={Boolean(mail.notify_status)} onChange={(value) => prefs("notify_status", value)} label="同步状态提醒" description="自动刷新暂停或连续失败时提醒我" /><Toggle checked={Boolean(mail.notify_changes)} onChange={(value) => prefs("notify_changes", value)} label="课表变动提醒" description="增删课、改时间或地点时提醒我" /><div className="button-row"><button className="button secondary" onClick={async () => { try { await api.post("api/email/test"); setNotice("测试邮件已发出，若未收到请检查垃圾邮件箱。"); } catch (err) { setNotice((err as Error).message); } }}><Mail /> 发送测试邮件</button><button className="button ghost" onClick={async () => { if (!await confirm({ title: "解绑通知邮箱？", message: "解绑后将停止所有邮件通知，邮箱地址会立即从本站删除。", confirmText: "解绑", danger: true })) return; try { apply(await api.post("api/email/remove")); toast("已解绑邮箱", "success"); } catch (err) { toast((err as Error).message, "error"); } }}>解绑邮箱</button></div></div>}{notice && <p className="form-notice">{notice}</p>}</section>;
}

function WidgetPanel({ me, onMeChange }: { me: Me; onMeChange: (me: Me) => void }) {
  const [notice, setNotice] = useState("");
  const [manual, setManual] = useState("");
  const { toast, confirm } = useFeedback();
  const enabled = Boolean(me.widget_url);
  const updateLinks = (result: any) => onMeChange({ ...me, widget_url: result.widget_url, mobile_url: result.mobile_url });
  const rotate = async () => {
    if (enabled && !await confirm({ title: "重新生成小组件链接？", message: "旧链接将立即失效，iOS 小组件需重新复制脚本；安卓 App 共用该凭证，也需重新配对。", confirmText: "重新生成" })) return;
    try { updateLinks(await api.post("api/widget/rotate")); setNotice(enabled ? "新链接已生成，请重新复制脚本。" : "链接已生成，下一步请复制脚本。"); }
    catch (err) { toast((err as Error).message, "error"); }
  };
  const copyScript = async () => {
    const pending = fetch("api/widget/script", { credentials: "same-origin", cache: "no-store" }).then((response) => { if (!response.ok) throw new Error(response.status === 404 ? "请先生成小组件链接" : "获取脚本失败"); return response.text(); });
    try {
      if (typeof ClipboardItem !== "undefined" && navigator.clipboard?.write) await navigator.clipboard.write([new ClipboardItem({ "text/plain": pending.then((text) => new Blob([text], { type: "text/plain" })) })]);
      else await copyText(await pending);
      setManual(""); setNotice("脚本已复制，请前往 Scriptable 新建脚本并粘贴。"); toast("小组件脚本已复制", "success");
    } catch {
      try { const text = await pending; setManual(text); setNotice("浏览器未允许写入剪贴板，请全选下方脚本手动复制。"); }
      catch (err) { setNotice((err as Error).message); }
    }
  };
  return <section className="connection-panel"><div className="connection-panel-head"><span className="connection-icon"><Smartphone /></span><div><h2>iOS 桌面小组件</h2><p>不用打开网页，也能看到下一节课</p></div><span className={`status-pill ${enabled ? "ok" : ""}`}><i />{enabled ? "已开启" : "未开启"}</span></div><div className="widget-preview"><div className="phone-widget"><span>南财课表 <small>今天</small></span><strong>下一节 · 课程名称</strong><p>10:05 — 11:30</p><p>教学楼 · 教室</p><i>桌面上的小小确定性</i></div><div><h3>今天、明天、这一周</h3><p>借助免费的 Scriptable，在 iPhone / iPad 桌面与锁屏展示课程，支持自动更新和课前本地通知。</p><a href="https://apps.apple.com/cn/app/scriptable/id1405459188" target="_blank" rel="noreferrer">下载 Scriptable <ExternalLink /></a></div></div><div className="button-row">{!enabled ? <button className="button primary" onClick={rotate}><Plus /> 生成小组件链接</button> : <><button className="button primary" onClick={copyScript}><Copy /> 复制脚本</button><button className="button secondary" onClick={rotate}><RefreshCw /> 重新生成</button><button className="button ghost" onClick={async () => { if (!await confirm({ title: "停用桌面小组件？", message: "链接将立即失效，iOS 小组件与安卓 App 均会停止同步。", confirmText: "停用", danger: true })) return; try { await api.post("api/widget/disable"); updateLinks({ widget_url: null, mobile_url: null }); setNotice("小组件链接已停用。"); } catch (err) { toast((err as Error).message, "error"); } }}>停用</button></>}</div>{enabled && <Toggle checked={me.widget_fetch !== false} onChange={async (value) => { try { await api.post("api/widget/fetch-pref", { enabled: value }); onMeChange({ ...me, widget_fetch: value }); setNotice(value ? "已开启手机网络直接获取课表。" : "已关闭，课表统一由服务器获取。"); } catch (err) { toast((err as Error).message, "error"); } }} label="优先使用手机网络获取课表" description="减少服务器对学校接口的访问，手机失败时仍由服务器兜底；同时对 iOS 与安卓生效" />}{manual && <textarea className="manual-copy" readOnly value={manual} onFocus={(e) => e.currentTarget.select()} aria-label="小组件脚本，手动全选复制" />}{notice && <p className="form-notice">{notice}</p>}<p className="form-hint"><ShieldCheck /> 完整脚本包含专属只读链接与代抓密钥，请勿转发给他人。</p><details className="connection-help"><summary>安装与使用步骤</summary><ol><li>安装 Scriptable，复制脚本，打开 Scriptable → 右上角 ＋ → 粘贴并保存。</li><li>长按手机桌面 → ＋ → Scriptable → 选择尺寸并添加。</li><li>编辑小组件，Script 选择保存的脚本；Parameter 可填 today、tomorrow、week 或 full。</li><li>参数后追加数字表示提前提醒分钟数，如 today 15；today 0 关闭提醒。</li><li>首次运行请授予通知权限。课表变化后再次运行脚本即可重排本地提醒。</li></ol></details></section>;
}

function AndroidPanel({ me, onMeChange }: { me: Me; onMeChange: (me: Me) => void }) {
  const [pairUrl, setPairUrl] = useState("");
  const [devices, setDevices] = useState<any[]>([]);
  const [notice, setNotice] = useState("");
  const { toast, confirm } = useFeedback();
  const enabled = Boolean(me.mobile_url);
  const loadDevices = useCallback(async () => { if (!enabled) return setDevices([]); try { const result = await api.get<any>("api/mobile/devices"); setDevices(result.devices || []); } catch { /* non-critical */ } }, [enabled]);
  useEffect(() => { void loadDevices(); }, [loadDevices]);
  const pair = async () => { try { const result = await api.post<any>("api/mobile/pair"); setPairUrl(result.pair_url); setNotice(`配对链接将在 ${Math.round(result.expires_in / 60)} 分钟后过期，仅限使用一次。`); } catch (err) { toast((err as Error).message, "error"); } };
  const create = async () => { try { const result = await api.post<any>("api/widget/rotate"); onMeChange({ ...me, widget_url: result.widget_url, mobile_url: result.mobile_url }); await pair(); } catch (err) { toast((err as Error).message, "error"); } };
  const rotate = async () => { if (await confirm({ title: "重新生成链接？", message: "旧链接与所有已绑定设备将立即失效，安卓 App 与 iOS 小组件都需要重新设置。", confirmText: "重新生成" })) await create(); };
  return <section className="connection-panel"><div className="connection-panel-head"><span className="connection-icon"><Smartphone /></span><div><h2>安卓 App</h2><p>手机课表、桌面小组件与上课通知</p></div></div><div className="android-download"><div><span className="eyebrow">NUFE FOR ANDROID</span><h3>把课表装进口袋</h3><p>App 2.0 起可直接在手机上登录学校，课表只保存在本机，无需本站账号。下方配对仅供旧版 1.x App 使用。</p></div><a className="button primary" href="android/latest.apk"><Download /> 下载最新版 App</a></div><details className="legacy-pairing" open={enabled}><summary>旧版 App 配对与设备管理 <ChevronRight /></summary><p className="panel-intro">配对后，旧版 App 可读取课程与个人信息，并协助使用手机网络同步课表。若手机丢失或链接外泄，请及时重新生成。</p><div className="button-row">{!enabled ? <button className="button primary" onClick={create}><Plus /> 生成配对链接</button> : <><button className="button primary" onClick={pair}><Link2 /> 绑定新设备</button><button className="button secondary" onClick={rotate}><RefreshCw /> 重新生成</button><button className="button ghost" onClick={async () => { if (!await confirm({ title: "停用安卓 App 链接？", message: "链接与所有已绑定设备将立即失效，iOS 小组件也会停止同步。", confirmText: "停用", danger: true })) return; try { await api.post("api/widget/disable"); onMeChange({ ...me, widget_url: null, mobile_url: null }); setPairUrl(""); setNotice("链接已停用。"); } catch (err) { toast((err as Error).message, "error"); } }}>停用</button></>}</div>{pairUrl && <div className="pair-link"><input value={pairUrl} readOnly aria-label="安卓配对链接" /><a className="button primary" href={pairUrl}>在 App 中打开</a><button className="button secondary" onClick={async () => { try { await copyText(pairUrl); toast("配对链接已复制", "success"); } catch { setNotice("请手动选择配对链接复制"); } }}><Copy /></button></div>}{notice && <p className="form-notice">{notice}</p>}{devices.length > 0 && <div className="device-list"><h3>已绑定设备</h3>{devices.map((device) => <div className="device-item" key={device.id}><span><Smartphone /></span><div><strong>{device.name}</strong><p>绑定于 {T.formatDateTime(device.created_at)} · 最近使用 {T.formatDateTime(device.last_seen_at)}</p></div><button className="button small ghost" onClick={async () => { if (!await confirm({ title: "撤销这台设备？", message: `“${device.name}”将无法再读取个人信息或参与手机代抓。若手机丢失，请重新生成链接。`, confirmText: "撤销", danger: true })) return; try { await api.post(`api/mobile/devices/${encodeURIComponent(device.id)}/revoke`); await loadDevices(); toast("设备已撤销", "success"); } catch (err) { toast((err as Error).message, "error"); } }}><Trash2 /> 撤销</button></div>)}</div>}</details><details className="connection-help"><summary>安装步骤</summary><ol><li>下载并安装最新版 nufe课表安卓 App。</li><li>新版 App 可直接登录；旧版通过一次性配对链接绑定。</li><li>在 App 内添加桌面小组件并开启上课通知。</li><li>国产定制系统请允许 App 自启动与后台不受限运行。</li></ol></details></section>;
}
