import { useState, type FormEvent } from "react";
import { ExternalLink, KeyRound, Laptop, LockKeyhole, ShieldCheck, Wifi, WifiOff } from "lucide-react";
import { api } from "../api";
import { relativeTime } from "../lib/time.js";
import { useCountdown } from "../lib/useCountdown";
import type { VpnSettings } from "../types";
import { PanelHeading, usePanelAction, usePanelData, type PanelProps } from "./ConnectionUI";
import { useFeedback } from "./Feedback";
import { LocalSubscriptionPanel } from "./LocalSubscriptionPanel";
import { Spinner } from "./UI";

interface SmsChallenge {
  need: "sms";
  flow_id: string;
  phone?: string;
  retry_after?: number;
  error?: string | null;
}

function VpnStatus({ vpn, student }: { vpn: VpnSettings; student: string }) {
  const local = vpn.mode === "local";
  const heading = local
    ? "本机连接器已启用"
    : vpn.enabled
      ? "课表同步和抢课正在使用学校 VPN"
      : "当前直接连接学校系统";
  const detail = local
    ? "学校 VPN 在自己的设备上运行，本站后台直接连接教务系统。"
    : vpn.enabled
      ? "课表刷新、登录续期和抢课都会通过学校 VPN 进行。"
      : vpn.logged_in
        ? "VPN 登录状态已保留，需要时可以重新启用。"
        : "使用学校官方 VPN 登录，密码仅用于本次登录，不会保存。";
  return (
    <>
      <PanelHeading
        icon={Wifi}
        title="学校 VPN"
        subtitle="校外访问教务系统，管理本机连接"
        tone={vpn.enabled || local ? "ok" : vpn.logged_in ? "info" : ""}
        status={!vpn.logged_in ? "未登录" : local ? "本机模式" : vpn.enabled ? "已启用" : "已登录 · 当前直连"}
      />
      <div className={`vpn-visual ${vpn.enabled || local ? "connected" : ""}`}>
        <span className="vpn-node">
          <Laptop />
        </span>
        <div className="vpn-path" aria-hidden="true">
          <i />
          <i />
          <i />
          <ShieldCheck />
        </div>
        <span className="vpn-node school">
          <Wifi />
        </span>
        <div>
          <strong>{heading}</strong>
          <p>{detail}</p>
        </div>
      </div>
      {vpn.logged_in && (
        <dl className="detail-list horizontal">
          <div>
            <dt>VPN 账号</dt>
            <dd>{vpn.student_id || student}</dd>
          </div>
          <div>
            <dt>最近登录</dt>
            <dd>{vpn.updated_at ? relativeTime(vpn.updated_at) : "—"}</dd>
          </div>
        </dl>
      )}
    </>
  );
}

export function VpnPanel({ me, onMeChange }: PanelProps) {
  const { data, setData, loading, retry, cancel } = usePanelData<VpnSettings>("api/webvpn");
  const vpn = data ?? me.webvpn ?? { enabled: false, logged_in: false };
  const [showLogin, setShowLogin] = useState(true);
  const [challenge, setChallenge] = useState<SmsChallenge | null>(null);
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [seconds, startTimer] = useCountdown();
  const [localBusy, setLocalBusy] = useState(false);
  const { toast, confirm } = useFeedback();
  const { run, busy, action, message, clear, setError } = usePanelAction();
  const disabled = busy || localBusy || loading;

  function apply(next: VpnSettings) {
    cancel();
    setData(next);
    onMeChange({ webvpn: next });
  }
  function reset() {
    setShowLogin(false);
    setPassword("");
    setCode("");
    setChallenge(null);
    startTimer(0);
    clear();
  }
  function login(event: FormEvent) {
    event.preventDefault();
    if (!password) return setError("请输入统一身份认证密码");
    void run("login", async () => {
      try {
        const next = await api.post<VpnSettings | SmsChallenge>("api/webvpn/login", {
          username: me.student_id,
          password,
        });
        if ("need" in next) {
          setChallenge(next);
          startTimer(next.retry_after ?? 0);
          if (next.error) setError(next.error);
        } else {
          apply(next);
          reset();
          toast("学校 VPN 已登录并启用", "success");
        }
      } finally {
        setPassword("");
      }
    });
  }
  function verify(event: FormEvent) {
    event.preventDefault();
    if (!challenge || !code.trim()) return setError("请输入短信验证码");
    void run("verify", async () => {
      apply(
        await api.post<VpnSettings>("api/webvpn/sms/verify", {
          flow_id: challenge.flow_id,
          code: code.trim(),
        }),
      );
      reset();
      toast("VPN 短信验证通过", "success");
    });
  }
  function resend() {
    if (!challenge || seconds > 0) return;
    void run("send", async () => {
      const sms = await api.post<{ retry_after: number; message: string }>("api/webvpn/sms/send", {
        flow_id: challenge.flow_id,
      });
      setChallenge({ ...challenge, error: null });
      startTimer(sms.retry_after || 60);
      toast(sms.message || "验证码已发送", "success");
    });
  }
  function toggle() {
    void run("toggle", async () => {
      const next = await api.post<VpnSettings>("api/webvpn/preference", { enabled: !vpn.enabled });
      apply(next);
      toast(
        next.enabled ? "VPN 已启用，课表同步和抢课将通过学校 VPN" : "VPN 已暂停，课表同步和抢课恢复直接连接",
        "success",
      );
    });
  }
  async function disconnect() {
    if (
      !(await confirm({
        title: "退出学校 VPN？",
        message: "退出后会删除本站保存的 VPN 登录状态并撤销本机连接器。课表同步和抢课将恢复直接连接。",
        confirmText: "退出并删除",
        danger: true,
      }))
    )
      return;
    await run("disconnect", async () => {
      const result = await api.post<{ webvpn: VpnSettings }>("api/webvpn/disconnect");
      apply(result.webvpn);
      reset();
      toast("已退出学校 VPN，并删除保存的登录状态", "success");
    });
  }

  return (
    <section className="connection-panel vpn-panel">
      <VpnStatus vpn={vpn} student={me.student_id} />
      {retry}
      {!vpn.logged_in &&
        showLogin &&
        (!challenge ? (
          <form className="vpn-form" onSubmit={login}>
            <label className="field">
              <span>VPN 账号</span>
              <input value={me.student_id} autoComplete="username" readOnly />
            </label>
            <label className="field">
              <span>统一身份认证密码</span>
              <input
                type="password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                disabled={busy}
                autoComplete="current-password"
                placeholder="仅用于本次登录"
              />
            </label>
            <div className="button-row">
              <button className="button primary" disabled={disabled}>
                {action === "login" ? <Spinner /> : <KeyRound />}登录并启用
              </button>
              <button type="button" className="button ghost" disabled={busy} onClick={reset}>
                取消
              </button>
            </div>
          </form>
        ) : (
          <form className="vpn-form" onSubmit={verify}>
            <h3>短信验证</h3>
            {!challenge.error && <p role="status">验证码已发送到 {challenge.phone || "绑定的手机"}</p>}
            <div className="code-field">
              <input
                aria-label="短信验证码"
                value={code}
                onChange={(e) => setCode(e.target.value)}
                disabled={busy}
                inputMode="numeric"
                autoComplete="one-time-code"
                placeholder="短信验证码"
                autoFocus
              />
              <button
                type="button"
                className="button secondary"
                disabled={disabled || seconds > 0}
                onClick={resend}
              >
                {action === "send" && <Spinner />}
                {seconds > 0 ? `${seconds} 秒后可重发` : "重新发送"}
              </button>
            </div>
            <div className="button-row">
              <button className="button primary" disabled={disabled}>
                {action === "verify" ? <Spinner /> : <ShieldCheck />}验证并启用
              </button>
              <button type="button" className="button ghost" onClick={reset} disabled={busy}>
                取消
              </button>
            </div>
          </form>
        ))}
      {message}
      <div className="button-row">
        {!vpn.logged_in && !showLogin && (
          <button className="button primary" disabled={disabled} onClick={() => setShowLogin(true)}>
            <LockKeyhole />
            登录学校 VPN
          </button>
        )}
        {vpn.logged_in && (
          <>
            <button className="button primary" disabled={disabled} onClick={toggle}>
              {action === "toggle" ? <Spinner /> : vpn.enabled ? <WifiOff /> : <Wifi />}
              {vpn.enabled ? "暂停 VPN" : vpn.mode === "local" ? "切回服务器 VPN" : "启用 VPN"}
            </button>
            <button className="button ghost" disabled={disabled} onClick={disconnect}>
              {action === "disconnect" && <Spinner />}退出学校 VPN
            </button>
          </>
        )}
        <a className="button ghost" href="https://vpn.nufe.edu.cn/portal" target="_blank" rel="noreferrer">
          学校官方 VPN <ExternalLink />
        </a>
      </div>
      {vpn.mode === "local" && <p className="form-hint">切回服务器 VPN 后，本机连接器将在下次心跳时暂停。</p>}
      {vpn.logged_in && (
        <LocalSubscriptionPanel
          blocked={loading || busy}
          onBusyChange={setLocalBusy}
          key={String(vpn.enabled)}
          onModeChange={(local) => {
            if (local !== (vpn.mode === "local"))
              apply({ ...vpn, mode: local ? "local" : "server", enabled: local ? false : vpn.enabled });
          }}
        />
      )}
      <details className="connection-help">
        <summary>学校 VPN 如何使用？</summary>
        <p>
          启用后，课表刷新、登录续期和抢课都会通过学校 VPN
          访问教务系统。暂停可恢复直接连接，退出会删除本站保存的 VPN 登录状态。
        </p>
      </details>
    </section>
  );
}
