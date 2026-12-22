import { useState, type ReactNode } from "react";
import {
  AlertCircle,
  Check,
  CheckCircle2,
  ChevronRight,
  Clock3,
  Laptop,
  LogOut,
  Moon,
  Palette,
  PenLine,
  RefreshCw,
  ShieldCheck,
  Sparkles,
  Sun,
  Trash2,
  UserRound,
  type LucideIcon,
} from "lucide-react";
import { api, ApiError, errorMessage, getCsrfToken } from "../api";
import { useFeedback } from "../components/Feedback";
import { PageHeading, Spinner, cx } from "../components/UI";
import { formatDateTime } from "../lib/time.js";
import { useApiResource } from "../lib/useApiResource";
import { useTheme } from "../theme";
import type { Me } from "../types";

interface SettingsProps {
  me: Me;
  onMeChange: (patch: Partial<Me>) => void;
  onLogout: () => void | Promise<void>;
  onLogoutAll: () => void | Promise<void>;
  onDeleted: () => void;
}

interface LogEntry {
  at: number;
  trigger: string;
  ok: boolean | 0 | 1;
  message: string | null;
}

const STATUS: Record<string, string> = {
  ok: "同步正常",
  error: "刷新失败",
  captcha: "需要验证码",
  needs_rebind: "需要重新登录",
  device: "由手机同步",
};
const TRIGGERS: Record<string, string> = {
  login: "登录",
  manual: "手动",
  scheduled: "定时",
  widget: "小组件",
  device: "手机",
  assist: "协助",
};
const STYLES = [
  ["modern", "简洁", Sparkles],
  ["sketch", "手帐", PenLine],
] as const;
const MODES = [
  ["auto", "跟随系统", Laptop],
  ["light", "浅色", Sun],
  ["dark", "深色", Moon],
] as const;

type Action = "forget" | "logout" | "logoutAll" | "delete";

function useAccountActions({ me, onMeChange, onLogout, onLogoutAll, onDeleted }: SettingsProps) {
  const [pending, setPending] = useState<Action | null>(null);
  const { confirm, toast } = useFeedback();

  const prompts = {
    forget: {
      title: "删除已保存的密码？",
      message: "当前登录仍然有效。登录过期后，你需要手动重新登录。",
      confirmText: "删除密码",
      danger: true,
    },
    logoutAll: {
      title: "在所有设备上退出？",
      message: "所有设备上的网页登录都会失效。下次打开本站时，需要重新登录。",
      confirmText: "全部退出",
    },
    delete: {
      title: "删除账号与所有数据？",
      message: `学号 ${me.student_id} 在本站的登录信息、密码、课表、同步记录、设备绑定和订阅链接都会被永久删除。此操作无法恢复。`,
      confirmText: "永久删除",
      danger: true,
    },
  };

  async function run(action: Action) {
    if (pending) return;
    if (action !== "logout" && !(await confirm(prompts[action]))) return;
    if (getCsrfToken() !== me.csrf) return;
    setPending(action);
    try {
      if (action === "logout") return await onLogout();
      if (action === "logoutAll") return await onLogoutAll();

      // A confirmed mutation can finish after navigating to another page.
      const url = action === "forget" ? "api/credentials/forget" : "api/account/delete";
      const result = await api.post<{ ok: boolean }>(url);
      if (!result?.ok) throw new Error("未能确认操作结果，请刷新后检查账号状态");
      if (getCsrfToken() !== me.csrf) return;
      if (action === "forget") {
        onMeChange({ cred_mode: "cookie" });
        toast("已删除保存的密码", "success");
      } else {
        onDeleted();
        toast("本站账号与数据已删除", "success");
      }
    } catch (error) {
      // The session handler already redirects on 401. That is not a deletion confirmation.
      if (!(error instanceof ApiError && error.status === 401)) toast(errorMessage(error), "error");
    } finally {
      setPending(null);
    }
  }
  return { pending, run };
}

function SectionHeading({
  icon: Icon,
  title,
  children,
}: {
  icon: LucideIcon;
  title: string;
  children?: ReactNode;
}) {
  return (
    <header className="settings-section-title">
      <span>
        <Icon aria-hidden="true" />
      </span>
      <h2>{title}</h2>
      {children}
    </header>
  );
}

function Account({ me, pending, run }: { me: Me } & ReturnType<typeof useAccountActions>) {
  const saved = me.cred_mode === "password";
  const hint = saved
    ? "登录过期时会自动重新登录。删除密码后需手动登录。"
    : me.sso_short
      ? "扫码登录有效期较短，过期后需要重新登录。"
      : "登录过期后需要手动重新登录。";
  return (
    <section className="settings-section account-section">
      <SectionHeading icon={UserRound} title="我的账号" />
      <div className="profile-card">
        <span className="profile-avatar" aria-hidden="true">
          {(me.name || "同学").slice(-2)}
        </span>
        <div>
          <h3>{me.name || "未命名"}</h3>
          <p>学号 {me.student_id || "—"}</p>
        </div>
        <span className={`status-pill ${me.status}`}>
          <i />
          {STATUS[me.status] || me.status}
        </span>
      </div>
      <div className="credential-note">
        <ShieldCheck />
        <div>
          <strong>{saved ? "已保存密码" : "未保存密码"}</strong>
          <p>{hint}</p>
        </div>
        {saved && (
          <button className="button ghost" disabled={!!pending} onClick={() => run("forget")}>
            {pending === "forget" && <Spinner />}删除密码
          </button>
        )}
      </div>
      <div className="button-row">
        <button className="button secondary" disabled={!!pending} onClick={() => run("logout")}>
          {pending === "logout" ? <Spinner /> : <LogOut />}退出当前设备
        </button>
        <button className="button ghost" disabled={!!pending} onClick={() => run("logoutAll")}>
          退出所有设备{pending === "logoutAll" ? <Spinner /> : <ChevronRight />}
        </button>
      </div>
    </section>
  );
}

function Appearance() {
  const { uiStyle, setUiStyle, mode, setMode } = useTheme();
  return (
    <section className="settings-section appearance-section">
      <SectionHeading icon={Palette} title="界面外观" />
      <div className="ui-style-options" role="group" aria-label="界面风格">
        {STYLES.map(([id, label, Icon]) => (
          <button
            key={id}
            className={cx("ui-style-option", uiStyle === id && "selected")}
            aria-pressed={uiStyle === id}
            onClick={() => setUiStyle(id)}
          >
            <span className={`style-preview ${id}`} aria-hidden="true">
              <i />
              <i />
              <i />
              <i />
              <i />
              <i />
            </span>
            <span className="style-caption">
              <Icon />
              {label}
              {uiStyle === id && <Check />}
            </span>
          </button>
        ))}
      </div>
      <div className="theme-mode-row">
        <span>颜色模式</span>
        <div className="segmented" role="group" aria-label="颜色模式">
          {MODES.map(([value, label, Icon]) => (
            <button
              className={mode === value ? "active" : ""}
              aria-pressed={mode === value}
              key={value}
              onClick={() => setMode(value)}
            >
              <Icon />
              {label}
            </button>
          ))}
        </div>
      </div>
    </section>
  );
}

function frequency(minutes?: number) {
  if (!minutes) return "—";
  if (minutes < 60) return `约每 ${minutes} 分钟`;
  return `约每 ${Number((minutes / 60).toFixed(1))} 小时`;
}

function SyncStatus({ me }: { me: Me }) {
  const { keepalive } = me;
  const next = me.refresh_pending
    ? "已排队"
    : me.next_refresh_at
      ? formatDateTime(me.next_refresh_at)
      : "已暂停";
  return (
    <section className="settings-section refresh-status">
      <SectionHeading icon={RefreshCw} title="自动同步" />
      <dl>
        <div>
          <dt>当前状态</dt>
          <dd>{STATUS[me.status] || me.status}</dd>
        </div>
        <div>
          <dt>上次成功</dt>
          <dd>{formatDateTime(me.last_success_at)}</dd>
        </div>
        <div>
          <dt>下次计划</dt>
          <dd>{next}</dd>
        </div>
        <div>
          <dt>刷新频率</dt>
          <dd>{frequency(me.refresh_target_minutes)}</dd>
        </div>
        {keepalive && (
          <>
            <div>
              <dt>保持登录</dt>
              <dd>{keepalive.paused ? "已暂停" : frequency(keepalive.every_minutes)}</dd>
            </div>
            <div>
              <dt>身份认证</dt>
              <dd>{keepalive.sso_ok == null ? "—" : keepalive.sso_ok ? "有效" : "已失效"}</dd>
            </div>
          </>
        )}
      </dl>
      {me.status !== "ok" && me.last_error && <p className="form-error">{me.last_error}</p>}
      <p className="form-hint">{me.refresh_reason || "同步时间会根据近期使用情况和课程安排自动调整。"}</p>
    </section>
  );
}

const PREVIEW_LIMIT = 5;

function isRefreshLog(data: unknown): data is LogEntry[] {
  return (
    Array.isArray(data) &&
    data.every(
      (entry) =>
        entry &&
        Number.isFinite(entry.at) &&
        typeof entry.trigger === "string" &&
        [0, 1, false, true].includes(entry.ok) &&
        (entry.message == null || typeof entry.message === "string"),
    )
  );
}

function SyncLog() {
  const {
    data: logs,
    pending,
    error,
    refresh,
  } = useApiResource<LogEntry[]>("api/refresh-log", { validate: isRefreshLog });
  const [expanded, setExpanded] = useState(false);
  const visible = expanded ? logs : logs?.slice(0, PREVIEW_LIMIT);
  return (
    <section className="settings-section refresh-log" aria-label="最近同步记录" aria-busy={pending}>
      <SectionHeading icon={Clock3} title="最近同步记录">
        <button
          className="icon-button"
          disabled={pending}
          onClick={refresh}
          aria-label="刷新记录"
          title="刷新记录"
        >
          {pending ? <Spinner /> : <RefreshCw />}
        </button>
      </SectionHeading>
      {pending && !logs && (
        <p className="log-state" role="status">
          正在读取同步记录…
        </p>
      )}
      {error && (
        <div className="log-error" role="alert">
          <AlertCircle />
          <p>
            {error}
            {logs?.length ? "，以下为上次读取的记录。" : ""}
          </p>
          <button className="button secondary" onClick={refresh}>
            重试
          </button>
        </div>
      )}
      {logs?.length === 0 && !error && !pending && <p className="log-state">暂无同步记录</p>}
      {!!visible?.length && (
        <ul>
          {visible.map((log, index) => (
            <li key={`${log.at}-${index}`}>
              {log.ok ? <CheckCircle2 /> : <AlertCircle className="failed" />}
              <div>
                <div className="log-title">
                  <strong>
                    {TRIGGERS[log.trigger] || log.trigger}同步{log.ok ? "成功" : "失败"}
                  </strong>
                  <time>{formatDateTime(log.at)}</time>
                </div>
                <p>{log.message || (log.ok ? "课表已同步" : "同步失败")}</p>
              </div>
            </li>
          ))}
        </ul>
      )}
      {logs && logs.length > PREVIEW_LIMIT && (
        <button className="button ghost full" aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>
          {expanded ? "收起记录" : `查看全部 ${logs.length} 条记录`}
        </button>
      )}
    </section>
  );
}

export function Settings(props: SettingsProps) {
  const actions = useAccountActions(props);
  return (
    <div className="settings-page">
      <PageHeading eyebrow="个人偏好" title="设置与账号" />
      <div className="settings-layout">
        <div className="settings-main">
          <Account me={props.me} {...actions} />
          <Appearance />
          <section className="settings-section danger-section">
            <SectionHeading icon={Trash2} title="删除账号与数据" />
            <p>
              此操作会永久删除本站保存的登录信息、密码、课表、同步记录、设备绑定和订阅链接。学校账号不受影响。
            </p>
            <button
              className="button secondary"
              disabled={!!actions.pending}
              onClick={() => actions.run("delete")}
            >
              {actions.pending === "delete" ? <Spinner /> : <Trash2 />}删除我的账号与所有数据
            </button>
          </section>
        </div>
        <aside className="settings-side">
          <SyncStatus me={props.me} />
          <SyncLog />
          <div className="security-footnote">
            <ShieldCheck />
            <p>登录信息和课表仅用于你开启的功能。你可以随时删除保存的密码或全部账号数据。</p>
          </div>
        </aside>
      </div>
    </div>
  );
}
