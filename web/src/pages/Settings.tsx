import { useCallback, useEffect, useState } from "react";
import { AlertCircle, Check, ChevronRight, Clock3, KeyRound, Laptop, LogOut, Moon, Palette, PenLine, RefreshCw, ShieldCheck, Sparkles, Sun, Trash2, UserRound } from "lucide-react";
import { api } from "../api";
import { useFeedback } from "../components/Feedback";
import { PageHeading, cx } from "../components/UI";
import { useTheme } from "../theme";
import * as T from "../lib/time.js";
import type { Me, ThemeMode } from "../types";

const STATUS: Record<string, string> = { ok: "同步正常", error: "刷新失败", captcha: "需要验证码", needs_rebind: "需要重新登录" };
const TRIGGERS: Record<string, string> = { login: "登录", manual: "手动", scheduled: "定时", widget: "小组件" };

export function Settings({ me, onMeChange, onLogout, onLogoutAll, onDeleted }: { me: Me; onMeChange: (me: Me) => void; onLogout: () => void; onLogoutAll: () => void; onDeleted: () => void }) {
  const { uiStyle, setUiStyle, mode, setMode } = useTheme();
  const [logs, setLogs] = useState<any[]>([]);
  const [logError, setLogError] = useState("");
  const { toast, confirm } = useFeedback();

  const loadLogs = useCallback(async () => {
    try { setLogs(await api.get<any[]>("api/refresh-log")); setLogError(""); }
    catch (err) { setLogError((err as Error).message); }
  }, []);
  useEffect(() => { void loadLogs(); }, [loadLogs]);

  const forget = async () => {
    if (!await confirm({ title: "删除已保存的密码？", message: "删除后，当现有登录态过期时需手动重新登录；当前有效的登录态不受影响。", confirmText: "删除密码", danger: true })) return;
    try { await api.post("api/credentials/forget"); onMeChange({ ...me, cred_mode: "cookie" }); toast("已删除保存的密码", "success"); }
    catch (err) { toast((err as Error).message, "error"); }
  };
  const logoutAll = async () => {
    if (await confirm({ title: "在所有设备上退出？", message: "当前账号在手机、电脑等所有浏览器上的登录会话都将被清除，需重新登录。", confirmText: "全部退出" })) onLogoutAll();
  };
  const remove = async () => {
    if (!await confirm({ title: "删除账号与所有数据？", message: "登录态、加密密码、课表、刷新记录、绑定设备及所有订阅链接将被立即清除，且不可恢复。", confirmText: "永久删除", danger: true })) return;
    try { await api.post("api/account/delete"); onDeleted(); }
    catch (err) { if ((err as any).status === 401) onDeleted(); else toast((err as Error).message, "error"); }
  };

  const pace = me.refresh_target_minutes ? `约每 ${me.refresh_target_minutes < 60 ? `${me.refresh_target_minutes} 分钟` : me.refresh_target_minutes % 60 === 0 ? `${me.refresh_target_minutes / 60} 小时` : `${(me.refresh_target_minutes / 60).toFixed(1)} 小时`}` : "—";

  return <div className="settings-page">
    <PageHeading eyebrow="PREFERENCES" title="设置与账号" description="管理你的个人数据、同步策略和界面偏好。" />
    <div className="settings-layout"><div className="settings-main">
      <section className="settings-section account-section"><div className="settings-section-title"><span><UserRound /></span><div><h2>我的账号</h2><p>通过学校统一身份认证识别身份</p></div></div><div className="profile-card"><span className="profile-avatar">{(me.name || "同学").slice(-2)}</span><div><h3>{me.name || "未命名"}</h3><p>学号 {me.student_id || "—"}</p></div><span className={`status-pill ${me.status}`}><i />{STATUS[me.status] || me.status}</span></div><div className="credential-note"><ShieldCheck /><div><strong>{me.cred_mode === "password" ? "已保存加密密码" : "仅保存加密登录态"}</strong><p>{me.cred_mode === "password" ? "登录态过期时，系统会自动重新登录续期。密码使用 AES-256-GCM 加密存储。" : me.sso_short ? "当前为扫码登录，未保存密码。本站会定时保活，但学校签发的短期登录态仍可能失效。" : "未保存密码，登录态过期后需要手动重新登录。"}</p></div>{me.cred_mode === "password" && <button className="button small ghost" onClick={forget}>删除密码</button>}</div><div className="button-row"><button className="button secondary" onClick={onLogout}><LogOut /> 退出当前设备</button><button className="button ghost" onClick={logoutAll}>退出所有设备 <ChevronRight /></button></div></section>

      <section className="settings-section appearance-section"><div className="settings-section-title"><span><Palette /></span><div><h2>外观与材质</h2><p>系统材质与手绘手帐，随时切换</p></div></div><div className="ui-style-options"><button className={cx("ui-style-option", uiStyle === "modern" && "selected")} aria-pressed={uiStyle === "modern"} onClick={() => setUiStyle("modern")}><div className="style-preview modern"><i /><span /><span /><b /></div><div><Sparkles /><span><strong>系统材质</strong><small>深灰、磨砂与液态玻璃</small></span>{uiStyle === "modern" && <Check />}</div></button><button className={cx("ui-style-option", uiStyle === "sketch" && "selected")} aria-pressed={uiStyle === "sketch"} onClick={() => setUiStyle("sketch")}><div className="style-preview sketch"><i /><span /><span /><b /></div><div><PenLine /><span><strong>手绘手帐</strong><small>纸张、涂鸦与手写质感</small></span>{uiStyle === "sketch" && <Check />}</div></button></div><div className="theme-mode-row"><span>颜色模式</span><div className="segmented">{([["auto", "跟随系统", Laptop], ["light", "浅色", Sun], ["dark", "深色", Moon]] as [ThemeMode, string, any][]).map(([value, label, Icon]) => <button className={mode === value ? "active" : ""} aria-pressed={mode === value} key={value} onClick={() => setMode(value)}><Icon />{label}</button>)}</div></div></section>

      <section className="settings-section danger-section"><div className="settings-section-title"><span><Trash2 /></span><div><h2>删除数据</h2><p>你的数据，始终由你决定</p></div></div><p>立即彻底删除本站保存的登录态、加密密码、课表数据、刷新记录、绑定设备与所有订阅链接。此操作不可恢复。</p><button className="button danger" onClick={remove}><Trash2 /> 删除我的账号与所有数据</button></section>
    </div><aside className="settings-side">
      <section className="settings-section refresh-status"><div className="settings-section-title compact"><span><RefreshCw /></span><div><h2>自动同步</h2></div><span className={`status-dot ${me.status}`} /></div><dl className="detail-list"><div><dt>当前状态</dt><dd>{STATUS[me.status] || me.status}</dd></div><div><dt>上次成功</dt><dd>{T.formatDateTime(me.last_success_at)}</dd></div><div><dt>下次计划</dt><dd>{me.next_refresh_at ? T.formatDateTime(me.next_refresh_at) : "已暂停"}</dd></div><div><dt>刷新频率</dt><dd>{pace}</dd></div>{me.keepalive && <><div><dt>登录保活</dt><dd>{me.keepalive.paused ? "已暂停" : `每 ${me.keepalive.every_minutes} 分钟`}</dd></div><div><dt>身份认证</dt><dd>{me.keepalive.sso_ok ? "有效" : "已失效"}</dd></div></>}</dl><p className="form-hint">刷新频率会根据活跃度、假期和课程变动动态调整。每节课课前 30 分钟会再次确认排课。</p></section>
      <section className="settings-section refresh-log"><div className="settings-section-title compact"><span><Clock3 /></span><div><h2>最近同步记录</h2></div><button className="icon-button" onClick={loadLogs} aria-label="刷新记录"><RefreshCw /></button></div>{logError ? <p className="form-error"><AlertCircle />{logError}</p> : <ul>{logs.length ? logs.slice(0, 8).map((log, index) => <li key={`${log.at}-${index}`}><i className={log.ok ? "ok" : "bad"} /><div><strong>{TRIGGERS[log.trigger] || log.trigger} · {log.ok ? "成功" : "失败"}</strong><span>{log.message || (log.ok ? "课表已同步" : "同步失败")}</span><time>{T.formatDateTime(log.at)}</time></div></li>) : <li className="empty-log">暂无同步记录</li>}</ul>}</section>
      <div className="security-footnote"><KeyRound /><p>会话 Cookie 加密存储，所有写操作均有 CSRF 防护。<a href="https://github.com/LokmenoWer/nufe-kebiao" target="_blank" rel="noreferrer">查看开源代码</a></p></div>
    </aside></div>
  </div>;
}
