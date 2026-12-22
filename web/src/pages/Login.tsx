import { useEffect, useState, type FormEvent, type KeyboardEvent } from "react";
import {
  ArrowRight,
  ChevronDown,
  Eye,
  EyeOff,
  Github,
  LockKeyhole,
  QrCode,
  RotateCw,
  ScanLine,
  ShieldCheck,
  UserRound,
} from "lucide-react";
import { REPO_URL, Spinner, StyleSwitcher, ThemeToggle } from "../components/UI";
import { useLogin, type LoginFlow } from "./login/useLogin";
import { Verification } from "./login/Verification";

function CampusTitle() {
  return (
    <div className="campus-title">
      <h1>
        南财课表
        <svg className="paper-flight" aria-hidden="true" viewBox="0 0 147 90" fill="none">
          <path
            d="M2 75C26 84 60 74 60 57C60 38 32 58 50 66C65 73 88 52 98 35"
            stroke="currentColor"
            strokeWidth="1.6"
            strokeLinecap="round"
            strokeDasharray="4 6"
          />
          <path
            d="M85 24 142 4l-20 45-15-15-6 7-1-12Z"
            fill="white"
            stroke="#24518a"
            strokeWidth="2.4"
            strokeLinejoin="round"
          />
          <path
            d="m101 40 2-11 38-24-32 29-8 6Z"
            fill="#77b8fb"
            stroke="#24518a"
            strokeWidth="1.7"
            strokeLinejoin="round"
          />
        </svg>
      </h1>
      <p lang="en">NUFE TIMETABLE</p>
    </div>
  );
}

function LoginTabs({ flow }: { flow: LoginFlow }) {
  const { mode, cancel, busy } = flow;
  function navigate(event: KeyboardEvent<HTMLDivElement>) {
    if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
    event.preventDefault();
    const first = event.key === "Home" || (event.key !== "End" && mode === "qr");
    const tab = event.currentTarget.querySelectorAll("button")[first ? 0 : 1];
    tab.focus();
    tab.click();
  }
  return (
    <div className="login-tabs" role="tablist" aria-label="登录方式" onKeyDown={navigate}>
      {(
        [
          ["pwd", "账号密码", UserRound],
          ["qr", "扫码登录", ScanLine],
        ] as const
      ).map(([value, label, Icon]) => (
        <button
          key={value}
          type="button"
          role="tab"
          aria-selected={value === mode}
          id={"tab-" + value}
          aria-controls="login-panel"
          tabIndex={value === mode ? 0 : -1}
          disabled={busy}
          onClick={() => {
            if (value !== mode) cancel(value);
          }}
        >
          <Icon />
          {label}
        </button>
      ))}
    </div>
  );
}

function QrPanel({ flow }: { flow: LoginFlow }) {
  const { result } = flow;
  const status = result?.qr_status;
  return (
    <div className="qr-login" aria-live="polite">
      {result?.qr_image ? (
        <div className="qr-frame">
          <img src={result.qr_image} alt="统一身份认证登录二维码" />
          {status !== "waiting" && (
            <div className="qr-overlay">
              {status === "scanned"
                ? "已扫描，请在手机上确认"
                : status === "expired"
                  ? "二维码已失效"
                  : "已确认，正在登录"}
            </div>
          )}
        </div>
      ) : (
        <div className="qr-placeholder">
          <QrCode />
          <span>同意下方说明后获取二维码</span>
        </div>
      )}
      <p>请用学校官方 App 扫一扫，在手机上确认登录。</p>
      <small>扫码登录无需输入密码，登录有效期较短。</small>
    </div>
  );
}

function LoginForm({ flow }: { flow: LoginFlow }) {
  const { mode, start, advance, result, busy, agree, setAgree, keepLogin, setKeepLogin, setError } = flow;
  const { studentId, setStudentId, remember, setRemember } = flow;
  const [password, setPassword] = useState("");
  const [visible, setVisible] = useState(false);
  useEffect(() => {
    setPassword("");
    setVisible(false);
  }, [mode]);
  const expired = result?.qr_status === "expired";
  const scanning = mode === "qr" && !!result?.qr_image && !expired;

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (busy || scanning) return;
    if (mode === "pwd") {
      if (!/^[0-9A-Za-z]{4,20}$/.test(studentId.trim()))
        return setError("请输入 4–20 位字母或数字组成的学号");
      if (!password) return setError("请输入统一身份认证密码");
    }
    if (!agree) {
      setError("请先勾选使用说明，确认授权登录");
      event.currentTarget.querySelector<HTMLInputElement>("#agreement")?.focus();
      return;
    }
    if (mode === "qr") return expired ? advance("qr/refresh") : start();
    await start({ student_id: studentId.trim(), password, remember_password: remember });
    setPassword("");
    setVisible(false);
  }

  const label = mode === "pwd" ? "登录并同步课表" : expired ? "刷新二维码" : "显示登录二维码";
  return (
    <>
      <div className="login-heading">
        <h2>欢迎回来</h2>
        <p>使用南京财经大学统一身份认证登录</p>
      </div>
      <LoginTabs flow={flow} />
      <form id="login-panel" role="tabpanel" aria-labelledby={"tab-" + mode} onSubmit={submit}>
        {mode === "pwd" ? (
          <div className="login-form">
            <label className="field">
              <span>学号</span>
              <div className="login-input">
                <UserRound />
                <input
                  value={studentId}
                  onChange={(e) => setStudentId(e.target.value)}
                  placeholder="请输入学号"
                  autoComplete="username"
                  autoCapitalize="none"
                  name="username"
                  maxLength={20}
                  disabled={busy}
                />
              </div>
            </label>
            <div className="field">
              <label htmlFor="password">密码</label>
              <div className="login-input">
                <LockKeyhole />
                <input
                  id="password"
                  name="password"
                  type={visible ? "text" : "password"}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="请输入统一身份认证密码"
                  autoComplete="current-password"
                  maxLength={128}
                  disabled={busy}
                />
                <button
                  type="button"
                  onClick={() => setVisible(!visible)}
                  aria-label={visible ? "隐藏密码" : "显示密码"}
                >
                  {visible ? <EyeOff /> : <Eye />}
                </button>
              </div>
            </div>
          </div>
        ) : (
          <QrPanel flow={flow} />
        )}
        <div className="login-options">
          <div className="login-preferences">
            <label className="check-row" title="公共设备请取消保持登录">
              <input
                type="checkbox"
                checked={keepLogin}
                disabled={busy || !!result?.qr_image}
                onChange={(e) => setKeepLogin(e.target.checked)}
              />
              保持登录 180 天
            </label>
            {mode === "pwd" && (
              <label className="check-row">
                <input
                  type="checkbox"
                  checked={remember}
                  disabled={busy}
                  onChange={(e) => setRemember(e.target.checked)}
                />
                保存密码自动续登
              </label>
            )}
          </div>
          {mode === "pwd" && remember && (
            <div className="inline-note warning">
              <LockKeyhole />
              <p>密码会加密保存在本站，仅用于登录过期后自动重新登录。你可以随时在设置中删除。</p>
            </div>
          )}
          <label className="check-row terms">
            <input
              type="checkbox"
              id="agreement"
              checked={agree}
              disabled={busy}
              onChange={(e) => {
                if (!e.target.checked && result?.qr_image) flow.cancel("qr");
                setAgree(e.target.checked);
                setError("");
              }}
            />
            <span>我已了解本站为非官方工具，同意本站登录学校系统并读取课表，可随时删除账号与全部数据。</span>
          </label>
        </div>
        {!scanning ? (
          <button className="button primary full login-submit" disabled={busy}>
            {busy ? (
              <>
                <Spinner />
                正在连接统一身份认证…
              </>
            ) : (
              <>
                {expired && <RotateCw />}
                {label}
                <ArrowRight />
              </>
            )}
          </button>
        ) : (
          <button className="button secondary full" type="button" onClick={() => flow.cancel("qr")}>
            取消扫码
          </button>
        )}
      </form>
    </>
  );
}

export function Login({ onSuccess }: { onSuccess: (csrf: string) => void }) {
  const flow = useLogin(onSuccess);
  useEffect(() => {
    document.title = "登录 · 南财课表";
  }, []);
  return (
    <main className="login-page">
      <CampusTitle />
      <div className="login-tools">
        <a href={REPO_URL} target="_blank" rel="noreferrer" aria-label="在 GitHub 查看南财课表开源项目">
          <Github />
          <span>GitHub</span>
        </a>
        <StyleSwitcher />
        <ThemeToggle />
      </div>
      <section className="login-box" aria-label="登录南财课表">
        {flow.result?.need && flow.result.need !== "qr" ? (
          <Verification flow={flow} key={flow.result.need} />
        ) : (
          <LoginForm flow={flow} />
        )}
        {flow.error && (
          <p className="form-error" role="alert">
            {flow.error}
          </p>
        )}
        <details className="privacy-note">
          <summary>
            <ShieldCheck />
            登录信息如何使用？
            <ChevronDown />
          </summary>
          <p>
            登录信息用于你开启的教务功能。默认仅保持登录状态，公共设备请取消保持登录。只有勾选保存密码，本站才会保存加密密码。你可以在设置中随时删除。
          </p>
          <p>本站与南京财经大学无隶属关系，课表信息以教务系统为准。</p>
        </details>
      </section>
    </main>
  );
}
