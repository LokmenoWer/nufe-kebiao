import { useState, type FormEvent } from "react";
import { ArrowLeft, ArrowRight, LockKeyhole, RotateCw, ShieldCheck } from "lucide-react";
import { api } from "../../api";
import { SliderCaptcha } from "../../components/SliderCaptcha";
import { Spinner } from "../../components/UI";
import { useCountdown } from "../../lib/useCountdown";
import type { LoginFlow } from "./useLogin";

export function Verification({ flow }: { flow: LoginFlow }) {
  const { result, busy, cancel, advance, replaceImage, setError } = flow;
  const [captcha, setCaptcha] = useState("");
  const [code, setCode] = useState("");
  const [trust, setTrust] = useState(true);
  const [notice, setNotice] = useState("");
  const [smsLeft, startCooldown] = useCountdown();
  if (!result) return null;
  const { need, method, phone, flow_id: flowId } = result;
  const otp = method === "otp";
  const title =
    need === "captcha"
      ? "图形验证码"
      : need === "slider"
        ? "完成安全验证"
        : otp
          ? "动态口令验证"
          : "短信二次认证";
  const hint =
    need === "captcha"
      ? "请输入图片中的字符，完成统一身份认证。"
      : need === "slider"
        ? "向右拖动滑块，补全拼图。"
        : otp
          ? "打开已绑定的身份验证器，输入当前动态口令。"
          : `验证码将发送到${phone || "绑定的手机"}。`;

  function submitCaptcha(e: FormEvent) {
    e.preventDefault();
    if (!captcha.trim()) return setError("请输入图形验证码");
    void advance("captcha", { captcha: captcha.trim() });
    setCaptcha("");
  }

  function submitMfa(e: FormEvent) {
    e.preventDefault();
    if (code.trim().length < 4) return setError("请输入完整的验证码");
    void advance("sms/verify", { code: code.trim(), trust_device: trust });
    setCode("");
  }

  function sendSms() {
    void flow.run(async (signal) => {
      const sms = await api.post<{ message?: string; retry_after?: number }>(
        "api/login/sms/send",
        { flow_id: flowId },
        { signal },
      );
      setNotice(sms.message || "验证码已发送");
      startCooldown(Math.max(30, sms.retry_after || 60));
    });
  }

  return (
    <div className="verification-step">
      <button className="back-link" onClick={() => cancel(flow.mode)}>
        <ArrowLeft />
        返回登录
      </button>
      <span className="verification-icon">{need === "mfa" ? <ShieldCheck /> : <LockKeyhole />}</span>
      <h2>{title}</h2>
      <p>{hint}</p>
      {need === "captcha" && (
        <form onSubmit={submitCaptcha} className="login-form">
          <div className="captcha-row">
            <img src={result.captcha_image} alt="图形验证码" />
            <button
              type="button"
              className="button secondary"
              disabled={busy}
              onClick={() => {
                setCaptcha("");
                void replaceImage("captcha-image");
              }}
            >
              <RotateCw />
              换一张
            </button>
          </div>
          <label className="field">
            <span>验证码</span>
            <input
              value={captcha}
              onChange={(e) => setCaptcha(e.target.value)}
              maxLength={16}
              autoComplete="off"
              placeholder="输入图中的字符"
              autoFocus
            />
          </label>
          <button className="button primary full" disabled={busy}>
            {busy ? <Spinner /> : <ArrowRight />}继续
          </button>
        </form>
      )}
      {need === "slider" && result.slider && (
        <SliderCaptcha
          challenge={result.slider}
          onSubmit={(drag) =>
            advance("slider", {
              canvas_length: drag.canvasLength,
              move_length: drag.moveLength,
              tracks: drag.tracks,
            })
          }
          onRefresh={() => replaceImage("slider/refresh")}
        />
      )}
      {need === "mfa" && (
        <form onSubmit={submitMfa} className="login-form">
          <div className="code-field">
            <input
              value={code}
              onChange={(e) => setCode(e.target.value)}
              inputMode="numeric"
              maxLength={10}
              autoComplete="one-time-code"
              placeholder={otp ? "动态口令" : "短信验证码"}
              aria-label={otp ? "动态口令" : "短信验证码"}
              autoFocus
            />
            {!otp && (
              <button
                type="button"
                className="button secondary"
                disabled={busy || smsLeft > 0}
                onClick={sendSms}
              >
                {smsLeft > 0 ? `${smsLeft} 秒后重发` : "发送验证码"}
              </button>
            )}
          </div>
          {result.can_trust !== false && (
            <label className="check-row">
              <input type="checkbox" checked={trust} onChange={(e) => setTrust(e.target.checked)} />
              信任这台设备，减少二次认证
            </label>
          )}
          <button className="button primary full" disabled={busy}>
            {busy ? <Spinner /> : <ShieldCheck />}验证并登录
          </button>
        </form>
      )}
      {notice && (
        <p className="form-notice" role="status">
          {notice}
        </p>
      )}
    </div>
  );
}
