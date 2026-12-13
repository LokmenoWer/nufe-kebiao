import { useCallback, useEffect, useState, type FormEvent } from "react";
import { Copy, Download, Link2, Plus, RefreshCw, ShieldCheck, Smartphone, Trash2, Wifi } from "lucide-react";
import { api } from "../api";
import { useFeedback } from "./Feedback";
import { Spinner } from "./UI";
import type { LocalVpnDevice, ProxySubscriptionSettings } from "../types";

type PairInfo = {
  device_id: string;
  pair_code: string;
  pair_url?: string;
  package_url?: string;
  expires_in: number;
};

function defaultPlatform() {
  const agent = navigator.userAgent.toLowerCase();
  if (agent.includes("windows")) return "windows-amd64";
  if (agent.includes("mac")) return "macos-arm64";
  return "linux-amd64";
}

export function LocalSubscriptionPanel() {
  const [settings, setSettings] = useState<ProxySubscriptionSettings>({ devices: [], platforms: [], targets: [] });
  const [source, setSource] = useState("");
  const [target, setTarget] = useState("mihomo");
  const [platform, setPlatform] = useState(defaultPlatform);
  const [busy, setBusy] = useState("");
  const [error, setError] = useState("");
  const [pairing, setPairing] = useState<PairInfo | null>(null);
  const { toast, confirm } = useFeedback();

  const load = useCallback(async (silent = false) => {
    try { setSettings(await api.get<ProxySubscriptionSettings>("api/proxy-subscription")); }
    catch (err) { if (!silent) setError((err as Error).message); }
  }, []);
  useEffect(() => { void load(); }, [load]);
  useEffect(() => {
    if (!settings.devices.some((device) => device.active || device.status === "pending")) return;
    const timer = window.setInterval(() => void load(true), 10_000);
    return () => window.clearInterval(timer);
  }, [settings.devices, load]);

  const create = async (event: FormEvent) => {
    event.preventDefault();
    if (!source.trim()) return setError("请粘贴原代理订阅链接");
    setBusy("create"); setError("");
    try {
      const result = await api.post<PairInfo & { subscription_url: string }>("api/proxy-subscription", {
        source_url: source.trim(), target, platform,
      });
      setPairing(result); setSource(""); await load();
      toast("智能订阅已生成，请完成本机配对", "success");
    } catch (err) { setError((err as Error).message); }
    finally { setBusy(""); }
  };
  const pair = async (device: LocalVpnDevice) => {
    setBusy(`pair-${device.id}`); setError("");
    try { setPairing(await api.post<PairInfo>("api/proxy-subscription/pair", { device_id: device.id })); }
    catch (err) { setError((err as Error).message); }
    finally { setBusy(""); }
  };
  const rotate = async (device: LocalVpnDevice) => {
    if (!await confirm({ title: "重新生成智能订阅？", message: "旧订阅链接将立即失效，代理客户端需要更换为新链接。", confirmText: "重新生成" })) return;
    setBusy(`rotate-${device.id}`);
    try { await api.post("api/proxy-subscription/rotate", { device_id: device.id }); await load(); toast("新订阅链接已生成", "success"); }
    catch (err) { toast((err as Error).message, "error"); }
    finally { setBusy(""); }
  };
  const remove = async (device: LocalVpnDevice) => {
    if (!await confirm({ title: "删除本机设备与订阅？", message: "本机连接器会在下次心跳时停止，原始订阅和智能订阅记录将从本站删除。", confirmText: "删除", danger: true })) return;
    setBusy(`remove-${device.id}`);
    try { await api.delete(`api/proxy-subscription/${encodeURIComponent(device.id)}`); setPairing(null); await load(); }
    catch (err) { toast((err as Error).message, "error"); }
    finally { setBusy(""); }
  };
  const copy = async (url: string) => {
    try { await navigator.clipboard.writeText(url); toast("订阅链接已复制", "success"); }
    catch { toast("复制失败，请手动选择链接复制", "error"); }
  };

  return <div className="local-subscription"><div className="local-subscription-head"><div><h3>本机智能订阅</h3><p>校园 VPN 与你的代理都在自己的设备上运行，本站不中继业务流量。</p></div><span className="local-only-badge"><ShieldCheck /> 纯本地转发</span></div><form className="local-subscription-form" onSubmit={create}><label className="field"><span>原代理订阅链接</span><input type="text" value={source} onChange={(event) => setSource(event.target.value)} placeholder="https://…" autoComplete="off" spellCheck={false} /></label><div className="local-subscription-options"><label className="field"><span>设备平台</span><select className="select" value={platform} onChange={(event) => setPlatform(event.target.value)}><option value="windows-amd64">Windows</option><option value="macos-arm64">macOS Apple 芯片</option><option value="macos-amd64">macOS Intel</option><option value="linux-amd64">Linux x64</option><option value="linux-arm64">Linux ARM64</option><option value="android">Android App</option></select></label><label className="field"><span>代理核心</span><select className="select" value={target} onChange={(event) => setTarget(event.target.value)}><option value="mihomo">Mihomo</option><option value="clash">Clash</option><option value="sing-box">sing-box</option></select></label></div><button className="button secondary" disabled={busy === "create"}>{busy === "create" ? <Spinner /> : <Plus />} 生成智能订阅</button></form>{pairing && <div className="pairing-ready"><strong>配对包已就绪（5 分钟内有效）</strong><p>运行连接器并保持在线，再把智能订阅导入代理客户端。配对后本站服务器隧道会停止，课表后台请求恢复直连。</p>{pairing.package_url && <a className="button primary" href={pairing.package_url}><Download /> 下载本机配对包</a>}{pairing.pair_url && <a className="button primary" href={pairing.pair_url}><Smartphone /> 在 Android App 中打开</a>}</div>}{error && <p className="form-error-block">{error}</p>}<div className="local-device-list">{settings.devices.map((device) => <article className="local-device" key={device.id}><div className="local-device-title"><span className={`status-pill ${device.online ? "ok" : device.active ? "info" : ""}`}><i />{device.online ? "本机在线" : device.active ? "等待心跳" : "未激活"}</span><strong>{device.platform}</strong><span>{device.target} · 127.0.0.1:{device.port}</span></div>{device.subscription_url && <div className="secret-link"><Link2 /><input value={device.subscription_url} readOnly aria-label="本机智能订阅链接" /><button className="button secondary" onClick={() => void copy(device.subscription_url!)}><Copy /> 复制</button></div>}{(device.device_error || device.last_error) && <p className="form-notice">{device.device_error || device.last_error}</p>}<div className="button-row"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void pair(device)}>{busy === `pair-${device.id}` ? <Spinner /> : <Wifi />} 重新配对</button><button className="button ghost" disabled={Boolean(busy)} onClick={() => void rotate(device)}><RefreshCw /> 轮换链接</button><button className="button ghost danger" disabled={Boolean(busy)} onClick={() => void remove(device)}><Trash2 /> 删除</button></div></article>)}</div><p className="form-hint"><ShieldCheck /> 原订阅地址与缓存配置加密保存；配对包和订阅链接都是凭证，请勿转发。</p></div>;
}
