import { useCallback, useEffect, useState } from "react";
import { AlertCircle, Check, ChevronRight, Clock3, Laptop, LogOut, Moon, Palette, PenLine, RefreshCw, ShieldCheck, Sparkles, Sun, Trash2, UserRound } from "lucide-react";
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
    if (!await confirm({ title: "删除已保存的密码？", message: "当前登录仍然有效；登录过期后，你需要手动重新登录。", confirmText: "删除密码", danger: true })) return;
    try { await api.post("api/credentials/forget"); onMeChange({ ...me, cred_mode: "cookie" }); toast("已删除保存的密码", "success"); }
    catch (err) { toast((err as Error).message, "error"); }
  };
  const logoutAll = async () => {
    if (await confirm({ title: "在所有设备上退出？", message: "这个账号将在所有手机、电脑和浏览器中退出，之后需要重新登录。", confirmText: "全部退出" })) onLogoutAll();
  };
  const remove = async () => {
    if (!await confirm({ title: "删除账号与所有数据？", message: "登录信息、密码、课表、同步记录、绑定设备和订阅链接都会立即删除。此操作无法恢复。", confirmText: "永久删除", danger: true })) return;
    try { await api.post("api/account/delete"); onDeleted(); }
    catch (err) { if ((err as any).status === 401) onDeleted(); else toast((err as Error).message, "error"); }
  };

  const pace = me.refresh_target_minutes ? `约每 ${me.refresh_target_minutes < 60 ? `${me.refresh_target_minutes} 分钟` : me.refresh_target_minutes % 60 === 0 ? `${me.refresh_target_minutes / 60} 小时` : `${(me.refresh_target_minutes / 60).toFixed(1)} 小时`}` : "—";

  return <div className="settings-page">
    <PageHeading eyebrow="账号与偏好" title="设置与账号" description="管理学校账号、课表同步、个人数据和界面外观。" />
    <div className="settings-layout"><div className="settings-main">
      <section className="settings-section account-section"><div className="settings-section-title"><span><UserRound /></span><div><h2>我的账号</h2><p>当前登录的学校账号</p></div></div><div className="profile-card"><span className="profile-avatar">{(me.name || "同学").slice(-2)}</span><div><h3>{me.name || "未命名"}</h3><p>学号 {me.student_id || "—"}</p></div><span className={`status-pill ${me.status}`}><i />{STATUS[me.status] || me.status}</span></div><div className="credential-note"><ShieldCheck /><div><strong>{me.cred_mode === "password" ? "已保存密码" : "未保存密码"}</strong><p>{me.cred_mode === "password" ? "登录状态过期时会自动重新登录。删除密码后，需要手动重新登录。" : me.sso_short ? "当前使用扫码登录，登录有效期较短；过期后需要重新登录。" : "登录状态过期后，需要手动重新登录。"}</p></div>{me.cred_mode === "password" && <button className="button small ghost" onClick={forget}>删除密码</button>}</div><div className="button-row"><button className="button secondary" onClick={onLogout}><LogOut /> 退出当前设备</button><button className="button ghost" onClick={logoutAll}>退出所有设备 <ChevronRight /></button></div></section>

      <section className="settings-section appearance-section"><div className="settings-section-title"><span><Palette /></span><div><h2>界面外观</h2><p>选择界面风格和颜色模式</p></div></div><div className="ui-style-options"><button className={cx("ui-style-option", uiStyle === "modern" && "selected")} aria-pressed={uiStyle === "modern"} onClick={() => setUiStyle("modern")}><div className="style-preview modern"><i /><span /><span /><b /></div><div><Sparkles /><span><strong>简洁</strong><small>磨砂背景，布局清晰</small></span>{uiStyle === "modern" && <Check />}</div></button><button className={cx("ui-style-option", uiStyle === "sketch" && "selected")} aria-pressed={uiStyle === "sketch"} onClick={() => setUiStyle("sketch")}><div className="style-preview sketch"><i /><span /><span /><b /></div><div><PenLine /><span><strong>手帐</strong><small>纸张背景，手绘装饰</small></span>{uiStyle === "sketch" && <Check />}</div></button></div><div className="theme-mode-row"><span>颜色模式</span><div className="segmented">{([["auto", "跟随系统", Laptop], ["light", "浅色", Sun], ["dark", "深色", Moon]] as [ThemeMode, string, any][]).map(([value, label, Icon]) => <button className={mode === value ? "active" : ""} aria-pressed={mode === value} key={value} onClick={() => setMode(value)}><Icon />{label}</button>)}</div></div></section>

      <section className="settings-section danger-section"><div className="settings-section-title"><span><Trash2 /></span><div><h2>删除账号与数据</h2><p>删除后无法恢复</p></div></div><p>你将退出本站，保存的登录信息、密码、课表、同步记录、绑定设备和订阅链接都会被删除。</p><button className="button danger" onClick={remove}><Trash2 /> 删除我的账号与所有数据</button></section>
    </div><aside className="settings-side">
      <section className="settings-section refresh-status"><div className="settings-section-title compact"><span><RefreshCw /></span><div><h2>自动同步</h2></div><span className={`status-dot ${me.status}`} /></div><dl className="detail-list"><div><dt>当前状态</dt><dd>{STATUS[me.status] || me.status}</dd></div><div><dt>上次成功</dt><dd>{T.formatDateTime(me.last_success_at)}</dd></div><div><dt>下次计划</dt><dd>{me.next_refresh_at ? T.formatDateTime(me.next_refresh_at) : "已暂停"}</dd></div><div><dt>刷新频率</dt><dd>{pace}</dd></div>{me.keepalive && <><div><dt>保持登录</dt><dd>{me.keepalive.paused ? "已暂停" : `每 ${me.keepalive.every_minutes} 分钟`}</dd></div><div><dt>身份认证</dt><dd>{me.keepalive.sso_ok ? "有效" : "已失效"}</dd></div></>}</dl><p className="form-hint">同步时间会根据课程安排自动调整，并在每节课前 30 分钟再次核对。</p></section>
      <section className="settings-section refresh-log"><div className="settings-section-title compact"><span><Clock3 /></span><div><h2>最近同步记录</h2></div><button className="icon-button" onClick={loadLogs} aria-label="刷新记录"><RefreshCw /></button></div>{logError ? <p className="form-error"><AlertCircle />{logError}</p> : <ul>{logs.length ? logs.slice(0, 8).map((log, index) => <li key={`${log.at}-${index}`}><i className={log.ok ? "ok" : "bad"} /><div><strong>{TRIGGERS[log.trigger] || log.trigger} · {log.ok ? "成功" : "失败"}</strong><span>{log.message || (log.ok ? "课表已同步" : "同步失败")}</span><time>{T.formatDateTime(log.at)}</time></div></li>) : <li className="empty-log">暂无同步记录</li>}</ul>}</section>
      <div className="security-footnote"><ShieldCheck /><p>登录信息和课表仅用于你开启的功能。你可以随时删除保存的密码或全部账号数据。</p></div>
    </aside></div>
  </div>;
}
