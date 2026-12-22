import { useState, type FormEvent } from "react";
import { BellRing, Mail } from "lucide-react";
import { api } from "../../api";
import { PanelHeading, usePanelAction, type PanelProps } from "../../components/ConnectionUI";
import { useFeedback } from "../../components/Feedback";
import { Spinner, Toggle } from "../../components/UI";
import { useCountdown } from "../../lib/useCountdown";
import type { MailSettings } from "../../types";

interface Verification {
  pending_email: string;
  retry_after: number;
  expires_in: number;
}

export function EmailPanel({ me, onMeChange }: PanelProps) {
  const mail = me.mail;
  const [email, setEmail] = useState(mail?.pending_email ?? "");
  const [code, setCode] = useState("");
  const [seconds, startTimer] = useCountdown();
  const { confirm } = useFeedback();
  const { run, action, busy, message, setNotice, clear } = usePanelAction();

  if (!mail?.available)
    return (
      <section className="connection-panel">
        <PanelHeading icon={Mail} title="邮件通知" subtitle="邮件通知暂不可用" />
        <div className="unavailable-state">
          <BellRing />
          <h3>当前站点暂未提供邮件通知</h3>
          <p>你仍可以使用日历订阅、手机小组件和安卓 App 查看课表。</p>
        </div>
      </section>
    );

  const verifying = Boolean(mail.pending_email && mail.pending_email === email.trim());
  function send(event: FormEvent) {
    event.preventDefault();
    if (seconds > 0) return;
    void run("send", async () => {
      const result = await api.post<Verification>("api/email/start", { email: email.trim() });
      onMeChange({ mail: { ...mail, pending_email: result.pending_email } });
      setEmail(result.pending_email);
      setCode("");
      startTimer(result.retry_after || 60);
      setNotice(
        `验证码已发送至 ${result.pending_email}，${Math.ceil(result.expires_in / 60)} 分钟内有效。如未收到，请检查垃圾邮件。`,
      );
    });
  }
  function verify(event: FormEvent) {
    event.preventDefault();
    void run("verify", async () => {
      if (!/^\d{6}$/.test(code)) throw new Error("请输入邮件中的 6 位数字验证码");
      const next = await api.post<MailSettings>("api/email/verify", { code });
      onMeChange({ mail: next });
      setEmail("");
      setCode("");
      startTimer(0);
      setNotice("邮箱已绑定。");
    });
  }
  function updatePreference(name: "notify_status" | "notify_changes", value: boolean) {
    void run(name, async () => {
      const next = await api.post<MailSettings>("api/email/prefs", {
        notify_status: mail?.notify_status ?? true,
        notify_changes: mail?.notify_changes ?? true,
        [name]: value,
      });
      onMeChange({ mail: next });
      setNotice("提醒设置已保存。");
    });
  }
  function testMail() {
    void run("test", async () => {
      await api.post("api/email/test");
      setNotice("测试邮件已发出，若未收到请检查垃圾邮件箱。");
    });
  }
  async function unbind() {
    if (
      !(await confirm({
        title: "解绑通知邮箱？",
        message: "解绑后将停止所有邮件通知，邮箱地址会立即从本站删除。",
        confirmText: "解绑",
        danger: true,
      }))
    )
      return;
    await run("unbind", async () => {
      onMeChange({ mail: await api.post<MailSettings>("api/email/remove") });
      setNotice("已解绑邮箱。");
    });
  }
  return (
    <section className="connection-panel">
      <PanelHeading
        icon={BellRing}
        title="邮件通知"
        subtitle="接收课表变动和同步异常邮件"
        status={mail.email ? "已绑定" : verifying ? "待验证" : "未绑定"}
        tone={mail.email ? "ok" : ""}
      />
      <p className="panel-intro">绑定后，即使未打开网页，也能收到同步暂停或课程变动的提醒。</p>
      {!mail.email ? (
        <>
          <form className="email-form" onSubmit={send}>
            <label className="field">
              <span>通知邮箱</span>
              <input
                type="email"
                required
                value={email}
                disabled={busy}
                onChange={(e) => {
                  setEmail(e.target.value);
                  setCode("");
                  clear();
                }}
                placeholder="you@example.com"
                autoComplete="email"
              />
            </label>
            <button className="button primary" disabled={busy || seconds > 0}>
              {action === "send" ? <Spinner /> : <Mail />}
              {seconds > 0 ? `${seconds} 秒后重发` : verifying ? "重新发送" : "发送验证码"}
            </button>
          </form>
          {verifying && (
            <form className="email-form email-verify" onSubmit={verify}>
              <label className="field">
                <span>6 位验证码</span>
                <input
                  value={code}
                  onChange={(e) => setCode(e.target.value.trim())}
                  disabled={busy}
                  inputMode="numeric"
                  autoComplete="one-time-code"
                  maxLength={6}
                  placeholder="查看你的收件箱"
                  autoFocus={seconds > 0}
                />
              </label>
              <button className="button primary" disabled={busy}>
                {action === "verify" && <Spinner />}验证并绑定
              </button>
            </form>
          )}
        </>
      ) : (
        <div className="email-bound">
          <div className="bound-address">
            <span>
              <Mail />
            </span>
            <div>
              <small>通知发送到</small>
              <strong>{mail.email}</strong>
            </div>
          </div>
          <Toggle
            disabled={busy}
            checked={mail.notify_status ?? true}
            onChange={(value) => updatePreference("notify_status", value)}
            label="同步状态提醒"
            description="自动刷新暂停或连续失败时提醒我"
          />
          <Toggle
            disabled={busy}
            checked={mail.notify_changes ?? true}
            onChange={(value) => updatePreference("notify_changes", value)}
            label="课表变动提醒"
            description="增删课、改时间或地点时提醒我"
          />
          <div className="button-row">
            <button className="button secondary" disabled={busy} onClick={testMail}>
              {action === "test" ? <Spinner /> : <Mail />}发送测试邮件
            </button>
            <button className="button ghost" disabled={busy} onClick={unbind}>
              {action === "unbind" && <Spinner />}解绑邮箱
            </button>
          </div>
        </div>
      )}
      {message}
    </section>
  );
}
