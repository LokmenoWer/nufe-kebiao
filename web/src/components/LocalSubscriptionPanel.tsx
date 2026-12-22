import { useEffect, useState, type FormEvent } from "react";
import { Download, Plus, RefreshCw, ShieldCheck, Smartphone, Trash2, Wifi } from "lucide-react";
import { api } from "../api";
import type { LocalVpnDevice, ProxySubscriptionSettings } from "../types";
import { useCountdown } from "../lib/useCountdown";
import { useFeedback } from "./Feedback";
import { Spinner } from "./UI";
import { SecretLink, usePanelAction, usePanelData } from "./ConnectionUI";

interface PairInfo {
  pair_url?: string;
  package_url?: string;
  expires_in: number;
}
interface Pairing extends PairInfo {
  device_id: string;
  subscription_url?: string;
}

const PLATFORMS: Record<string, string> = {
  "windows-amd64": "Windows",
  "macos-arm64": "macOS Apple 芯片",
  "macos-amd64": "macOS Intel",
  "linux-amd64": "Linux x64",
  "linux-arm64": "Linux ARM64",
  android: "Android App",
};
const TARGETS: Record<string, string> = {
  mihomo: "Mihomo",
  clash: "Clash",
  "sing-box": "sing-box",
};
const DEVICE_STATUS = { active: "等待心跳", paused: "已暂停", revoked: "已撤销", pending: "等待配对" };

function defaultPlatform() {
  const agent = navigator.userAgent.toLowerCase();
  if (agent.includes("android")) return "android";
  if (agent.includes("windows")) return "windows-amd64";
  if (agent.includes("mac")) return "macos-arm64";
  return "linux-amd64";
}

interface LocalProps {
  blocked: boolean;
  onBusyChange: (busy: boolean) => void;
  onModeChange: (local: boolean) => void;
}

function PairingLinks({ pairing, seconds }: { pairing: Pairing; seconds: number }) {
  return (
    <div className="pairing-ready">
      {seconds > 0 ? (
        <>
          <strong>配对包已就绪，剩余 {seconds} 秒</strong>
          <p>
            运行连接器并保持在线，再把智能订阅导入代理客户端。配对后本站服务器隧道停止，后台请求恢复直连。
          </p>
          {pairing.package_url && (
            <a className="button primary" href={pairing.package_url}>
              <Download />
              下载本机配对包
            </a>
          )}
          {pairing.pair_url && (
            <a className="button primary" href={pairing.pair_url}>
              <Smartphone />在 Android App 中打开
            </a>
          )}
        </>
      ) : (
        <p role="status">配对包已过期。请在对应设备下点击“重新配对”。</p>
      )}
    </div>
  );
}

export function LocalSubscriptionPanel({ blocked, onBusyChange, onModeChange }: LocalProps) {
  const { data, setData, loading, load, retry, cancel } =
    usePanelData<ProxySubscriptionSettings>("api/proxy-subscription");
  const [source, setSource] = useState("");
  const [target, setTarget] = useState("mihomo");
  const [platform, setPlatform] = useState(defaultPlatform);
  const [pairing, setPairing] = useState<Pairing | null>(null);
  const [seconds, startTimer] = useCountdown();
  const { confirm } = useFeedback();
  const { run, action, busy, message, setNotice } = usePanelAction();
  const disabled = busy || blocked;
  const devices = data?.devices ?? [];
  const active = devices.some((item) => item.active);
  const poll = active || devices.some((item) => item.status === "pending") || seconds > 0;
  const availablePlatforms = data?.platforms.length ? data.platforms : Object.keys(PLATFORMS);
  const targets = data?.targets.length ? data.targets : Object.keys(TARGETS);
  const selectedPlatform = availablePlatforms.includes(platform) ? platform : availablePlatforms[0];
  const selectedTarget = targets.includes(target) ? target : targets[0];

  useEffect(() => onBusyChange(busy), [busy, onBusyChange]);
  useEffect(() => {
    if (data && !disabled) onModeChange(active);
  }, [active, data, disabled, onModeChange]);
  useEffect(() => {
    if (!poll || disabled) return;
    const refresh = () => {
      if (!document.hidden) void load();
    };
    const timer = window.setInterval(refresh, 10_000);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [load, poll, disabled]);
  useEffect(() => {
    if (blocked) cancel();
    else if (!data) void load();
  }, [blocked, cancel, data, load]);

  function showPairing(next: Pairing) {
    setPairing(next);
    startTimer(next.expires_in);
  }

  function create(event: FormEvent) {
    event.preventDefault();
    void run("create", async () => {
      if (!source.trim()) throw new Error("请粘贴原代理订阅链接");
      cancel();
      const result = await api.post<Pairing>("api/proxy-subscription", {
        source_url: source.trim(),
        target: selectedTarget,
        platform: selectedPlatform,
      });
      setSource("");
      showPairing(result);
      setNotice("智能订阅已生成，请完成本机配对。");
      await load();
    });
  }
  function pair(device: LocalVpnDevice) {
    void run("pair-" + device.id, async () => {
      const next = await api.post<PairInfo>("api/proxy-subscription/pair", { device_id: device.id });
      showPairing({ ...next, device_id: device.id });
    });
  }
  async function rotate(device: LocalVpnDevice) {
    if (
      !(await confirm({
        title: "重新生成智能订阅？",
        message: "旧订阅链接将立即失效，代理客户端需要更换为新链接。",
        confirmText: "重新生成",
      }))
    )
      return;
    await run("rotate-" + device.id, async () => {
      cancel();
      const result = await api.post<{ subscription_url: string }>("api/proxy-subscription/rotate", {
        device_id: device.id,
      });
      setData(
        (prev) =>
          prev && {
            ...prev,
            devices: prev.devices.map((item) =>
              item.id === device.id ? { ...item, subscription_url: result.subscription_url } : item,
            ),
          },
      );
      setPairing((prev) =>
        prev?.device_id === device.id ? { ...prev, subscription_url: result.subscription_url } : prev,
      );
      setNotice("新订阅链接已生成，请在代理客户端中更换。");
    });
  }
  async function remove(device: LocalVpnDevice) {
    if (
      !(await confirm({
        title: "删除本机设备与订阅？",
        message: "本机连接器会在下次心跳时停止，原始订阅和智能订阅记录将从本站删除。",
        confirmText: "删除",
        danger: true,
      }))
    )
      return;
    await run("remove-" + device.id, async () => {
      cancel();
      await api.delete(`api/proxy-subscription/${encodeURIComponent(device.id)}`);
      setData((prev) => prev && { ...prev, devices: prev.devices.filter((item) => item.id !== device.id) });
      setPairing((prev) => (prev?.device_id === device.id ? null : prev));
      setNotice("已删除设备与订阅。");
    });
  }

  return (
    <div className="local-subscription">
      <div className="local-subscription-head">
        <div>
          <h3>本机智能订阅</h3>
          <p>校园 VPN 与你的代理都在自己的设备上运行，本站不中继业务流量。</p>
        </div>
        <span className="local-only-badge">
          <ShieldCheck />
          纯本地转发
        </span>
      </div>
      <form className="local-subscription-form" onSubmit={create}>
        <label className="field">
          <span>原代理订阅链接</span>
          <input
            type="text"
            inputMode="url"
            value={source}
            disabled={disabled}
            onChange={(e) => setSource(e.target.value)}
            placeholder="https://…"
            autoComplete="off"
            spellCheck={false}
          />
        </label>
        <div className="local-subscription-options">
          <label className="field">
            <span>设备平台</span>
            <select
              className="select"
              disabled={disabled}
              value={selectedPlatform}
              onChange={(e) => setPlatform(e.target.value)}
            >
              {availablePlatforms.map((key) => (
                <option key={key} value={key}>
                  {PLATFORMS[key] || key}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            <span>代理核心</span>
            <select
              className="select"
              disabled={disabled}
              value={selectedTarget}
              onChange={(e) => setTarget(e.target.value)}
            >
              {targets.map((key) => (
                <option key={key} value={key}>
                  {TARGETS[key] || key}
                </option>
              ))}
            </select>
          </label>
        </div>
        <button className="button secondary" disabled={disabled}>
          {action === "create" ? <Spinner /> : <Plus />}生成智能订阅
        </button>
      </form>
      {message}
      {pairing && (
        <>
          <PairingLinks pairing={pairing} seconds={seconds} />
          {pairing.subscription_url && !devices.some((item) => item.id === pairing.device_id) && (
            <SecretLink label="本机智能订阅链接" value={pairing.subscription_url} />
          )}
        </>
      )}
      {loading && !data && <Spinner label="读取本机设备" />}
      {retry}
      <div className="local-device-list">
        {devices.map((device) => (
          <article className="local-device" key={device.id}>
            <div className="local-device-title">
              <span className={`status-pill ${device.online ? "ok" : device.active ? "info" : ""}`}>
                <i />
                {device.online ? "本机在线" : DEVICE_STATUS[device.status]}
              </span>
              <strong>{PLATFORMS[device.platform] || device.platform}</strong>
              <span>
                {device.target} · 127.0.0.1:{device.port}
              </span>
            </div>
            {device.subscription_url && (
              <SecretLink label="本机智能订阅链接" value={device.subscription_url} disabled={disabled} />
            )}
            {(device.device_error || device.last_error) && (
              <p className="form-error-block" role="alert">
                {device.device_error || device.last_error}
              </p>
            )}
            <div className="button-row">
              <button className="button secondary" disabled={disabled} onClick={() => pair(device)}>
                {action === "pair-" + device.id ? <Spinner /> : <Wifi />}重新配对
              </button>
              <button className="button ghost" disabled={disabled} onClick={() => rotate(device)}>
                {action === "rotate-" + device.id ? <Spinner /> : <RefreshCw />}轮换链接
              </button>
              <button className="button ghost danger" disabled={disabled} onClick={() => remove(device)}>
                {action === "remove-" + device.id ? <Spinner /> : <Trash2 />}删除
              </button>
            </div>
          </article>
        ))}
      </div>
      <p className="form-hint">
        <ShieldCheck />
        原订阅地址与缓存配置加密保存。配对包和订阅链接都是凭证，请勿转发。
      </p>
    </div>
  );
}
