import { Download, Laptop, ListChecks, RefreshCw, ShieldCheck, Zap } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { api, errorMessage, getCsrfToken } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { Spinner } from "../../components/UI";
import { formatDateTime } from "../../lib/time.js";

interface AssistantStatus {
  enabled: boolean;
  last_seen_at: number | null;
  features: string[];
  sync_seq: number;
  synced_seq: number;
  synced_at: number | null;
}

const ASSISTANT_PATH = "api/course-selection/assistant";
const REQUIRED_FEATURES = ["multiple", "preference_limit", "seat_swap", "race"];
const PLATFORM_NAMES: Record<string, string> = {
  "windows-amd64": "Windows 64 位",
  "macos-arm64": "macOS · Apple 芯片",
  "macos-amd64": "macOS · Intel",
  "linux-amd64": "Linux · x86_64",
  "linux-arm64": "Linux · ARM64",
};

function defaultPlatform() {
  const agent = navigator.userAgent.toLowerCase();
  if (agent.includes("mac")) return "macos-arm64";
  return agent.includes("windows") ? "windows-amd64" : "linux-amd64";
}

function isOnline(status: AssistantStatus) {
  return Boolean(status.last_seen_at && Date.now() / 1000 - status.last_seen_at < 45);
}

function PairingStatus({ status }: { status: AssistantStatus }) {
  const online = isOnline(status);
  const features = status.features || [];
  const outdated = online && !REQUIRED_FEATURES.every((feature) => features.includes(feature));
  const raceSupport = !online
    ? ""
    : !features.includes("race")
      ? "当前版本不支持并行抢一门，服务器将代为执行。下载新版可在本机并行抢课。"
      : features.includes("parallel_first")
        ? "支持首轮并行提交全部志愿"
        : "当前助手支持分批并行。下载 1.6.0 版助手，首轮可并行提交全部志愿。";
  const detail = [
    status.last_seen_at
      ? `最近在线 ${formatDateTime(status.last_seen_at)}`
      : "下载个人配对包，解压并运行即可开始",
    status.synced_at ? `已同步 ${formatDateTime(status.synced_at)}` : "",
    raceSupport,
  ]
    .filter(Boolean)
    .join(" · ");
  return (
    <div className="assistant-status" role="status">
      <span className={online && !outdated ? "online" : ""} />
      <div>
        <strong>
          {outdated
            ? "助手需要更新"
            : online
              ? "本地助手运行中"
              : status.enabled
                ? "已配对，当前离线"
                : "尚未配对本地助手"}
        </strong>
        <p>{detail}</p>
      </div>
    </div>
  );
}

async function downloadPackage(platform: string) {
  const response = await fetch(`${ASSISTANT_PATH}/package/${platform}`, {
    method: "POST",
    headers: { "X-CSRF-Token": getCsrfToken() || "" },
    credentials: "same-origin",
    signal: AbortSignal.timeout(120_000),
  });
  if (!response.ok) {
    const body = await response.json().catch(() => null);
    throw new Error(typeof body?.detail === "string" ? body.detail : "配对包生成失败");
  }
  const url = URL.createObjectURL(await response.blob());
  const link = document.createElement("a");
  link.href = url;
  link.download = `nufe-selection-helper-${platform}.zip`;
  document.body.append(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function Assistant() {
  const [platform, setPlatform] = useState(defaultPlatform);
  const [status, setStatus] = useState<AssistantStatus>();
  const [action, setAction] = useState<"load" | "download" | "sync" | "revoke" | null>("load");
  const [error, setError] = useState("");
  const { toast, confirm } = useFeedback();

  const session = useRef<AbortController | null>(null);

  useEffect(() => {
    const controller = new AbortController();
    session.current = controller;
    const { signal } = controller;
    api
      .get<AssistantStatus>(ASSISTANT_PATH, { signal })
      .then(setStatus)
      .catch((err) => {
        if (!signal.aborted) setError(errorMessage(err));
      })
      .finally(() => {
        if (!signal.aborted) setAction(null);
      });
    return () => controller.abort();
  }, []);

  async function sync(signal: AbortSignal) {
    const requested = await api.post<AssistantStatus>(`${ASSISTANT_PATH}/sync`, {}, { signal });
    let current = requested;
    setStatus(current);
    for (let i = 0; i < 10 && current.synced_seq < requested.sync_seq; i++) {
      await new Promise((resolve) => window.setTimeout(resolve, 500));
      current = await api.get<AssistantStatus>(ASSISTANT_PATH, { signal });
      setStatus(current);
    }
    if (current.synced_seq >= requested.sync_seq) toast("本地助手已同步最新抢课方案", "success");
    else
      toast(
        isOnline(current)
          ? "已发送同步请求，请等待助手自动同步或更新到新版"
          : "已记录同步请求，启动本地助手后将自动获取最新方案",
      );
  }

  async function perform(operation: NonNullable<typeof action>) {
    const signal = session.current?.signal;
    if (action || !signal || signal.aborted) return;
    if (
      operation === "revoke" &&
      !(await confirm({
        title: "解绑本地助手？",
        message: "已下载的配置将立即失效。",
        confirmText: "解绑",
        danger: true,
      }))
    )
      return;

    setAction(operation);
    setError("");
    try {
      if (operation === "sync") {
        await sync(signal);
        return;
      }
      if (operation === "download") {
        // Generating a package invalidates the previous pairing. Finish the
        // initiated download even if the user navigates to another tab.
        await downloadPackage(platform);
        toast("助手已下载，解压后运行即可", "success");
      } else if (operation === "revoke") {
        await api.post(`${ASSISTANT_PATH}/revoke`, {}, { signal });
        toast("本地助手已解绑", "success");
      }
      setStatus(await api.get<AssistantStatus>(ASSISTANT_PATH, { signal }));
    } catch (err) {
      if (!signal.aborted) setError(errorMessage(err));
    } finally {
      if (!signal.aborted) setAction(null);
    }
  }

  return (
    <div className="assistant-layout">
      <section className="assistant-hero">
        <div className="assistant-illustration" aria-hidden>
          <Laptop />
          <span>
            <Zap />
          </span>
          <i />
          <i />
        </div>
        <span className="eyebrow">本地助手</span>
        <h2>在自己的电脑上运行抢课</h2>
        <p>
          本地助手使用你的电脑网络访问学校系统，适合需要通过校园网或学校 VPN
          选课的情况。下载的配对文件仅供本人使用。
        </p>
        <div className="assistant-features">
          <span>
            <ShieldCheck /> 使用本人网络
          </span>
          <span>
            <RefreshCw /> 断线后继续
          </span>
          <span>
            <ListChecks /> 查看选课记录
          </span>
        </div>
      </section>
      <section className="assistant-setup" aria-label="助手配对" aria-busy={!!action}>
        {action === "load" ? (
          <div className="assistant-status">
            <Spinner /> 正在获取助手状态…
          </div>
        ) : (
          status && <PairingStatus status={status} />
        )}
        {error && (
          <p className="form-error" role="alert">
            {error}
          </p>
        )}
        <label className="field">
          <span>选择操作系统</span>
          <select
            className="select"
            value={platform}
            disabled={!!action}
            onChange={(e) => setPlatform(e.target.value)}
          >
            {Object.entries(PLATFORM_NAMES).map(([key, name]) => (
              <option key={key} value={key}>
                {name}
              </option>
            ))}
          </select>
        </label>
        {status?.enabled && <p className="form-hint">重新下载会让之前的配对包失效。</p>}
        <button className="button primary full" disabled={!!action} onClick={() => perform("download")}>
          {action === "download" ? (
            <>
              <Spinner /> 正在生成配对包…
            </>
          ) : (
            <>
              <Download /> 下载本地助手
            </>
          )}
        </button>
        {status?.enabled && (
          <button className="button secondary full" disabled={!!action} onClick={() => perform("sync")}>
            {action === "sync" ? (
              <>
                <Spinner /> 正在通知本地助手…
              </>
            ) : (
              <>
                <RefreshCw /> 立即同步抢课方案
              </>
            )}
          </button>
        )}
        <p className="form-hint">助手运行时按 r + 回车可主动同步方案。配置文件包含你的账号凭证，请勿分享。</p>
        <div className="button-row">
          <button className="button ghost small" disabled={!!action} onClick={() => perform("load")}>
            <RefreshCw /> 刷新助手状态
          </button>
          {status?.enabled && (
            <button className="button ghost small" disabled={!!action} onClick={() => perform("revoke")}>
              解绑当前助手
            </button>
          )}
        </div>
      </section>
    </div>
  );
}
