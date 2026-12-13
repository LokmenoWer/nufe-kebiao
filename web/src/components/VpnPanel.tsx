import { useCallback, useEffect, useState, type FormEvent } from "react";
import { ExternalLink, KeyRound, LockKeyhole, ShieldCheck, Wifi, WifiOff } from "lucide-react";
import { api } from "../api";
import { useFeedback } from "./Feedback";
import { LocalSubscriptionPanel } from "./LocalSubscriptionPanel";
import { Spinner } from "./UI";
import * as T from "../lib/time.js";
import type { Me, VpnSettings } from "../types";

export function VpnPanel({ me, onMeChange, autoOpen = false }: { me: Me; onMeChange: (me: Me) => void; autoOpen?: boolean }) {
  const [vpn, setVpn] = useState<VpnSettings>(me.webvpn || { enabled: false, logged_in: false, student_id: me.student_id });
  const [form, setForm] = useState<"none" | "password" | "sms">(autoOpen && !vpn.logged_in ? "password" : "none");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [flowId, setFlowId] = useState("");
  const [phone, setPhone] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [smsLeft, setSmsLeft] = useState(0);
  const { toast, confirm } = useFeedback();

  const apply = useCallback((next: VpnSettings) => {
    setVpn(next);
    onMeChange({ ...me, webvpn: next });
  }, [me, onMeChange]);
  useEffect(() => { api.get<VpnSettings>("api/webvpn").then(setVpn).catch((err) => setError(err.message)); }, []);
  useEffect(() => {
    if (smsLeft <= 0) return;
    const timer = window.setInterval(() => setSmsLeft((value) => Math.max(0, value - 1)), 1000);
    return () => window.clearInterval(timer);
  }, [smsLeft]);

  const toggle = async () => {
    setBusy(true); setError("");
    try { const next = await api.post<VpnSettings>("api/webvpn/preference", { enabled: !vpn.enabled }); apply(next); toast(next.enabled ? "VPN 已启用，课表同步和抢课将通过学校 VPN" : "VPN 已暂停，课表同步和抢课恢复直接连接", "success"); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };
  const login = async (event: FormEvent) => {
    event.preventDefault();
    if (!password) return setError("请输入统一身份认证密码");
    setBusy(true); setError("");
    try {
      const next = await api.post<any>("api/webvpn/login", { username: me.student_id, password });
      setPassword("");
      if (next.need === "sms") { setFlowId(next.flow_id); setPhone(next.phone || ""); setSmsLeft(next.retry_after || 0); setForm("sms"); }
      else { apply(next); setForm("none"); toast("学校 VPN 已登录并启用", "success"); }
    } catch (err) { setError((err as Error).message); }
    finally { setBusy(false); setPassword(""); }
  };
  const verify = async (event: FormEvent) => {
    event.preventDefault();
    if (!code.trim()) return setError("请输入短信验证码");
    setBusy(true); setError("");
    try { const next = await api.post<VpnSettings>("api/webvpn/sms/verify", { flow_id: flowId, code: code.trim() }); apply(next); setForm("none"); toast("VPN 短信验证通过", "success"); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };
  const send = async () => {
    setBusy(true);
    try { const next = await api.post<any>("api/webvpn/sms/send", { flow_id: flowId }); setSmsLeft(next.retry_after || 60); toast(next.message || "验证码已发送", "success"); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };
  const disconnect = async () => {
    if (!await confirm({ title: "退出学校 VPN？", message: "退出后，课表同步和抢课将恢复直接连接，本站保存的 VPN 登录状态也会删除。VPN 密码不会被保存。", confirmText: "退出并删除", danger: true })) return;
    setBusy(true);
    try { const result = await api.post<any>("api/webvpn/disconnect"); apply(result.webvpn); setForm("none"); toast("已退出学校 VPN，并删除保存的登录状态", "success"); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  return <section className="connection-panel vpn-panel"><div className="connection-panel-head"><span className="connection-icon"><Wifi /></span><div><h2>学校 VPN</h2><p>无法直接访问教务系统时，通过学校 VPN 同步课表和抢课</p></div><span className={`status-pill ${vpn.enabled ? "ok" : vpn.logged_in ? "info" : ""}`}><i />{!vpn.logged_in ? "未登录" : vpn.enabled ? "已启用" : "已登录 · 当前直连"}</span></div><div className={`vpn-visual ${vpn.enabled ? "connected" : ""}`}><span className="vpn-node"><LaptopIcon /></span><div className="vpn-path"><i /><i /><i /><ShieldCheck /></div><span className="vpn-node school"><Wifi /></span><div><strong>{vpn.enabled ? "课表同步和抢课正在使用学校 VPN" : "当前直接连接学校系统"}</strong><p>{vpn.enabled ? "课表刷新、登录续期和抢课都会通过学校 VPN 进行。" : vpn.logged_in ? "VPN 登录状态已保留，需要时可以重新启用。" : "使用学校官方 VPN 登录，密码仅用于本次登录，不会保存。"}</p></div></div>{vpn.logged_in && <dl className="detail-list horizontal"><div><dt>VPN 账号</dt><dd>{vpn.student_id || me.student_id}</dd></div><div><dt>最近登录</dt><dd>{vpn.updated_at ? T.relativeTime(vpn.updated_at) : "—"}</dd></div></dl>}{vpn.logged_in && <LocalSubscriptionPanel />}{form === "password" && <form className="vpn-form" onSubmit={login}><label className="field"><span>VPN 账号</span><input value={me.student_id} readOnly /></label><label className="field"><span>统一身份认证密码</span><input type="password" value={password} onChange={(e) => setPassword(e.target.value)} autoComplete="current-password" placeholder="仅用于本次登录" autoFocus /></label><div className="button-row"><button className="button primary" disabled={busy}>{busy ? <Spinner /> : <KeyRound />} 登录并启用</button><button type="button" className="button ghost" onClick={() => { setForm("none"); setError(""); }}>取消</button></div></form>}{form === "sms" && <form className="vpn-form" onSubmit={verify}><h3>短信验证</h3><p>验证码已发送到 {phone || "绑定的手机"}</p><div className="code-field"><input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" autoComplete="one-time-code" placeholder="短信验证码" autoFocus /><button type="button" className="button secondary" disabled={busy || smsLeft > 0} onClick={send}>{smsLeft > 0 ? `${smsLeft} 秒后可重发` : "重新发送"}</button></div><div className="button-row"><button className="button primary" disabled={busy}>{busy ? <Spinner /> : <ShieldCheck />} 验证并启用</button><button type="button" className="button ghost" onClick={() => setForm("none")}>取消</button></div></form>}{error && <p className="form-error-block">{error}</p>}<div className="button-row">{!vpn.logged_in && form === "none" && <button className="button primary" onClick={() => setForm("password")}><LockKeyhole /> 登录学校 VPN</button>}{vpn.logged_in && <button className="button primary" disabled={busy} onClick={toggle}>{vpn.enabled ? <WifiOff /> : <Wifi />}{vpn.enabled ? "暂停 VPN" : "启用 VPN"}</button>}{vpn.logged_in && <button className="button ghost" onClick={disconnect}>退出学校 VPN</button>}<a className="button ghost" href="https://vpn.nufe.edu.cn/portal" target="_blank" rel="noreferrer">学校官方 VPN <ExternalLink /></a></div><details className="connection-help"><summary>学校 VPN 如何使用？</summary><p>启用后，课表刷新、登录续期和抢课都会通过学校 VPN 访问教务系统。暂停后恢复直接连接；退出后会删除本站保存的 VPN 登录状态。</p></details></section>;
}

function LaptopIcon() { return <span className="laptop-glyph" aria-hidden="true">NUFE</span>; }
