import { useCallback, useEffect, useRef, useState, type FormEvent } from "react";
import { ArrowLeft, ArrowRight, BookOpen, CalendarDays, Check, Eye, EyeOff, KeyRound, LockKeyhole, Moon, QrCode, RotateCw, ScanLine, ShieldCheck, Sun } from "lucide-react";
import { api } from "../api";
import type { LoginResult } from "../types";
import { Logo, OpenSourceCard, Spinner, StyleSwitcher } from "../components/UI";
import { useTheme } from "../theme";
import { SliderCaptcha } from "../components/SliderCaptcha";
import { mergeLoginResult } from "../lib/login.js";

type Stage = "form" | "captcha" | "slider" | "mfa";

export function Login({ onSuccess }: { onSuccess: (csrf: string) => void }) {
  const { resolved, setMode: setThemeMode } = useTheme();
  const [mode, setMode] = useState<"pwd" | "qr">("pwd");
  const [stage, setStage] = useState<Stage>("form");
  const [studentId, setStudentId] = useState("");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [remember, setRemember] = useState(false);
  const [keepLogin, setKeepLogin] = useState(true);
  const [agree, setAgree] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [flowId, setFlowId] = useState<string | null>(null);
  const [result, setResult] = useState<LoginResult | null>(null);
  const [captcha, setCaptcha] = useState("");
  const [code, setCode] = useState("");
  const [trust, setTrust] = useState(true);
  const [smsLeft, setSmsLeft] = useState(0);
  const [notice, setNotice] = useState("");
  const polling = useRef(false);

  useEffect(() => { document.title = "登录 · 南财课表"; }, []);

  const cancelFlow = useCallback(() => {
    if (flowId) void api.post("api/login/cancel", { flow_id: flowId }).catch(() => {});
    setFlowId(null);
    setResult(null);
  }, [flowId]);

  const handleResult = useCallback((next: LoginResult) => {
    if (next.ok && next.csrf) {
      setFlowId(null);
      onSuccess(next.csrf);
      return;
    }
    setResult((current) => mergeLoginResult(current, next));
    setFlowId(next.flow_id || null);
    setError(next.error || "");
    if (next.need === "captcha") { setStage("captcha"); setCaptcha(""); }
    else if (next.need === "slider") setStage("slider");
    else if (next.need === "mfa") { setStage("mfa"); setCode(""); setSmsLeft(0); }
    else setStage("form");
  }, [onSuccess]);

  useEffect(() => {
    if (mode !== "qr" || stage !== "form" || !flowId || result?.qr_status === "expired" || !result?.qr_image) return;
    const timer = window.setTimeout(async () => {
      if (polling.current || document.hidden) return;
      polling.current = true;
      try { handleResult(await api.post<LoginResult>("api/login/qr/poll", { flow_id: flowId })); }
      catch (err) { setError((err as Error).message); }
      finally { polling.current = false; }
    }, result.qr_status === "confirmed" ? 1000 : 2000);
    return () => window.clearTimeout(timer);
  }, [mode, stage, flowId, result, handleResult]);

  useEffect(() => {
    if (smsLeft <= 0) return;
    const timer = window.setInterval(() => setSmsLeft((value) => Math.max(0, value - 1)), 1000);
    return () => window.clearInterval(timer);
  }, [smsLeft]);

  const switchMode = (next: "pwd" | "qr") => {
    if (next !== mode) cancelFlow();
    setMode(next);
    setStage("form");
    setError("");
  };

  const submitLogin = async (event: FormEvent) => {
    event.preventDefault();
    if (!/^[0-9A-Za-z]{4,20}$/.test(studentId.trim())) return setError("请输入 4–20 位学号");
    if (!password) return setError("请输入统一身份认证密码");
    if (!agree) return setError("请先阅读并同意使用说明");
    setBusy(true); setError("");
    try {
      handleResult(await api.post<LoginResult>("api/login", { student_id: studentId.trim(), password, remember_password: remember, keep_login: keepLogin, agree_terms: true }));
      setPassword("");
    } catch (err) { setError((err as Error).message); setPassword(""); }
    finally { setBusy(false); }
  };

  const startQr = async () => {
    if (!agree) return setError("请先阅读并同意使用说明");
    setBusy(true); setError("");
    try { handleResult(await api.post<LoginResult>("api/login/qr/start", { agree_terms: true, keep_login: keepLogin })); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  const back = () => { cancelFlow(); setStage("form"); setError(""); setNotice(""); setSmsLeft(0); };

  const submitCaptcha = async (event: FormEvent) => {
    event.preventDefault();
    if (!captcha.trim() || !flowId) return setError("请输入图形验证码");
    setBusy(true); setError("");
    try { handleResult(await api.post<LoginResult>("api/login/captcha", { flow_id: flowId, captcha: captcha.trim() })); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  const sendSms = async () => {
    if (!flowId) return;
    setBusy(true); setError("");
    try {
      const next = await api.post<LoginResult>("api/login/sms/send", { flow_id: flowId });
      setNotice(next.message || "验证码已发送");
      setSmsLeft(Math.max(30, Math.ceil(next.retry_after || 60)));
    } catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  const verifyMfa = async (event: FormEvent) => {
    event.preventDefault();
    if (code.trim().length < 4 || !flowId) return setError("请输入完整的验证码");
    setBusy(true); setError("");
    try { handleResult(await api.post<LoginResult>("api/login/sms/verify", { flow_id: flowId, code: code.trim(), trust_device: trust })); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  const refreshQr = async () => {
    if (!flowId) return startQr();
    setBusy(true);
    try { handleResult(await api.post<LoginResult>("api/login/qr/refresh", { flow_id: flowId })); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(false); }
  };

  return <main className="login-page">
    <section className="login-story">
      <div className="login-story-top"><Logo /><span className="unofficial-badge">非官方工具</span></div>
      <div className="story-copy">
        <span className="eyebrow">课表与课程安排</span>
        <h1><span className="illuminated-initial">你</span>的课程安排，<br /><span>随时查，及时同步。</span></h1>
        <p>登录后查看本学期课表，按周或按日安排时间，<br className="desktop-only" />还可同步到系统日历和手机桌面。</p>
      </div>
      <div className="story-board" aria-hidden="true">
        <div className="manuscript-frame"><i className="corner tl" /><i className="corner tr" /><i className="corner bl" /><i className="corner br" />
          <div className="mini-calendar">
            <div className="mini-calendar-head"><span><small>课表示例</small>本周课程安排</span><CalendarDays /></div>
            <div className="mini-week"><span>一<small>07</small></span><span className="active">二<small>08</small></span><span>三<small>09</small></span><span>四<small>10</small></span><span>五<small>11</small></span></div>
            <div className="mini-class mint"><i /><div><small>08:20 — 09:45</small><strong>课程名称</strong><span>教学楼 · 教室</span></div><BookOpen /></div>
            <div className="mini-class lilac"><i /><div><small>10:05 — 11:30</small><strong>下一节课程</strong><span>校区 · 上课地点</span></div><BookOpen /></div>
            <div className="mini-note"><Check /> 已与教务系统同步</div>
          </div>
        </div>
        <svg className="margin-vine" viewBox="0 0 90 180" fill="none"><path d="M73 174C52 148 77 129 48 108S49 69 29 48 30 19 19 5M59 139c-17 1-22-10-22-10s15-5 22 10Zm-5-22c17-3 23-15 23-15s-15-4-23 15ZM43 98C27 94 23 84 23 84s15-2 20 14ZM42 77c14-5 17-16 17-16s-13-1-17 16ZM29 48C14 45 10 34 10 34s14-1 19 14Z" stroke="currentColor" strokeWidth="1" /><path d="M19 5c10 6 11 15 0 22C8 20 9 11 19 5Z" stroke="currentColor" /></svg>
      </div>
      <div className="story-features"><span><RotateCw /> 自动同步</span><span><ShieldCheck /> 课前提醒</span><span><CalendarDays /> 多设备查看</span></div>
    </section>

    <section className="login-workspace">
      <div className="login-tools"><StyleSwitcher /><button className="icon-button login-theme-toggle" onClick={() => setThemeMode(resolved === "dark" ? "light" : "dark")} aria-label={resolved === "dark" ? "切换到浅色" : "切换到深色"}>{resolved === "dark" ? <Sun /> : <Moon />}</button></div>
      <div className="mobile-login-logo"><Logo /></div>
      <div className="login-box">
        {stage === "form" ? <>
          <div className="login-heading"><span className="eyebrow">账号登录</span><h2>登录南财课表</h2><p>使用学校统一身份认证账号登录并同步课表。</p></div>
          <OpenSourceCard className="login-source-card" />
          <div className="login-tabs" role="tablist" aria-label="登录方式">
            <button role="tab" aria-selected={mode === "pwd"} onClick={() => switchMode("pwd")}><KeyRound /> 账号密码</button>
            <button role="tab" aria-selected={mode === "qr"} onClick={() => switchMode("qr")}><ScanLine /> 扫码登录</button>
          </div>
          {mode === "pwd" ? <form id="nufe-login" onSubmit={submitLogin} className="login-form">
            <label className="field"><span>学号</span><input value={studentId} onChange={(e) => setStudentId(e.target.value)} placeholder="请输入你的学号" inputMode="numeric" autoComplete="username" maxLength={20} autoFocus /></label>
            <label className="field"><span>统一身份认证密码</span><div className="password-field"><input type={showPassword ? "text" : "password"} value={password} onChange={(e) => setPassword(e.target.value)} placeholder="请输入密码" autoComplete="current-password" maxLength={128} /><button type="button" onClick={() => setShowPassword(!showPassword)} aria-label={showPassword ? "隐藏密码" : "显示密码"}>{showPassword ? <EyeOff /> : <Eye />}</button></div></label>
            <label className="check-row"><input type="checkbox" checked={remember} onChange={(e) => setRemember(e.target.checked)} /><span>保存密码，登录过期后自动重新登录 <small>（可选）</small></span></label>
            {remember && <div className="inline-note warning"><LockKeyhole /><p>密码将加密保存在本站，仅用于登录过期后的自动重新登录。你可以随时在“设置”中删除。</p></div>}
          </form> : <div className="qr-login">
            {result?.qr_image ? <div className="qr-frame"><img src={result.qr_image} alt="统一身份认证登录二维码" />{result.qr_status !== "waiting" && <div className="qr-overlay">{result.qr_status === "scanned" ? "已扫描，请在手机上确认" : result.qr_status === "expired" ? "二维码已失效" : "已确认，正在登录"}</div>}</div> : <div className="qr-placeholder"><QrCode /><span>二维码将在这里出现</span></div>}
            <p>{result?.qr_status === "scanned" ? "等待手机确认…" : "打开学校官方 App → 扫一扫 → 确认登录"}</p>
            {result?.qr_status === "expired" ? <button className="button primary full" disabled={busy} onClick={refreshQr}>{busy ? <Spinner /> : <RotateCw />} 刷新二维码</button> : !result?.qr_image && <button className="button primary full" disabled={!agree || busy} onClick={startQr}>{busy ? <Spinner /> : <QrCode />} 显示登录二维码</button>}
            <div className="inline-note warning"><ShieldCheck /><p>扫码登录无需在本站填写密码，但登录有效期较短。需要长期自动同步时，可使用账号密码登录并选择保存密码。</p></div>
          </div>}
          <div className="login-options">
            <label className="check-row"><input type="checkbox" checked={keepLogin} onChange={(e) => setKeepLogin(e.target.checked)} /><span>在此设备保持登录 180 天 <small>（公共设备请取消）</small></span></label>
            <label className="check-row terms"><input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} /><span>我已了解本站为非官方工具，同意本站登录学校系统并读取我的课表；我可以随时删除账号与全部数据。</span></label>
          </div>
          {mode === "pwd" && <button type="submit" form="nufe-login" className="button primary full login-submit" disabled={!agree || busy}>{busy ? <Spinner /> : <LockKeyhole />} {busy ? "正在登录统一身份认证…" : "登录并同步课表"} {!busy && <ArrowRight />}</button>}
          {error && <p className="form-error" role="alert">{error}</p>}
        </> : <div className="verification-step">
          <button className="back-link" onClick={back}><ArrowLeft /> 返回登录</button>
          <span className="verification-icon">{stage === "mfa" ? <ShieldCheck /> : <LockKeyhole />}</span>
          <h2>{stage === "captcha" ? "需要图形验证码" : stage === "slider" ? "完成安全验证" : result?.method === "otp" ? "动态口令验证" : "短信二次认证"}</h2>
          <p>{stage === "captcha" ? "学校统一身份认证要求输入图形验证码，请填写下方图片中的字符。" : stage === "slider" ? "请拖动滑块完成拼图，验证通过后即可继续登录。" : result?.method === "otp" ? "打开已绑定的身份验证器 App，输入当前动态口令。" : `验证码将发送到 ${result?.phone || "绑定的手机"}。`}</p>
          {stage === "captcha" && <form onSubmit={submitCaptcha} className="login-form"><div className="captcha-row"><img src={result?.captcha_image} alt="图形验证码" /><button type="button" className="button secondary" onClick={async () => { if (!flowId) return; try { handleResult(await api.post("api/login/captcha-image", { flow_id: flowId })); } catch (err) { setError((err as Error).message); } }}><RotateCw /> 换一张</button></div><label className="field"><span>验证码</span><input value={captcha} onChange={(e) => setCaptcha(e.target.value)} placeholder="输入图中的字符" autoFocus /></label><button className="button primary full" disabled={busy}>{busy ? <Spinner /> : <ArrowRight />} 继续</button></form>}
          {stage === "slider" && result?.slider && <SliderCaptcha challenge={result.slider} onSubmit={async (drag) => { if (!flowId) return; try { handleResult(await api.post("api/login/slider", { flow_id: flowId, canvas_length: drag.canvasLength, move_length: drag.moveLength, tracks: drag.tracks })); } catch (err) { setError((err as Error).message); } }} onRefresh={async () => { if (!flowId) return; try { handleResult(await api.post("api/login/slider/refresh", { flow_id: flowId })); } catch (err) { setError((err as Error).message); } }} />}
          {stage === "mfa" && <form onSubmit={verifyMfa} className="login-form"><div className="code-field"><input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" autoComplete="one-time-code" placeholder={result?.method === "otp" ? "动态口令" : "短信验证码"} aria-label={result?.method === "otp" ? "动态口令" : "短信验证码"} autoFocus />{result?.method !== "otp" && <button type="button" className="button secondary" disabled={busy || smsLeft > 0} onClick={sendSms}>{smsLeft > 0 ? `${smsLeft} 秒后重发` : "发送验证码"}</button>}</div>{result?.can_trust !== false && <label className="check-row"><input type="checkbox" checked={trust} onChange={(e) => setTrust(e.target.checked)} /><span>信任这台设备，之后减少二次认证</span></label>}<button className="button primary full" disabled={busy}>{busy ? <Spinner /> : <ShieldCheck />} 验证并登录</button></form>}
          {notice && <p className="form-notice">{notice}</p>}{error && <p className="form-error" role="alert">{error}</p>}
        </div>}
        <details className="privacy-note"><summary><ShieldCheck /> 登录信息如何使用？</summary><p>登录信息仅用于同步课表。默认保存登录状态；选择保存密码后，可在登录过期时自动重新登录。你可在“设置”中删除保存的密码或全部账号数据。</p></details>
      </div>
      <footer className="login-footer"><span>非官方工具，与南京财经大学无隶属关系</span><span>课表信息请以教务系统为准</span></footer>
    </section>
  </main>;
}
