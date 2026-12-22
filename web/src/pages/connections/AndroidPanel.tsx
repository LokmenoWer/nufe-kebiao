import { useState } from "react";
import { ChevronRight, Download, Link2, Plus, RefreshCw, Smartphone, Trash2 } from "lucide-react";
import { api } from "../../api";
import {
  PanelHeading,
  SecretLink,
  usePanelAction,
  usePanelData,
  type DeviceLinks,
  type PanelProps,
} from "../../components/ConnectionUI";
import { useFeedback } from "../../components/Feedback";
import { Spinner } from "../../components/UI";
import { formatDateTime } from "../../lib/time.js";
import { useCountdown } from "../../lib/useCountdown";

interface Device {
  id: string;
  name: string;
  created_at: number;
  last_seen_at: number | null;
}
interface Pairing {
  pair_url: string;
  expires_in: number;
}

export function AndroidPanel({ me, onMeChange }: PanelProps) {
  const enabled = Boolean(me.mobile_url);
  const [pairUrl, setPairUrl] = useState("");
  const [seconds, startTimer] = useCountdown();
  const { confirm } = useFeedback();
  const { run, action, busy, message, setNotice } = usePanelAction();
  const { data, loading, load, retry, cancel, setData } = usePanelData<{ devices: Device[] }>(
    enabled ? "api/mobile/devices" : null,
    me.mobile_url,
  );

  function resetLinks(links: DeviceLinks) {
    cancel();
    setData(null);
    setPairUrl("");
    startTimer(0);
    onMeChange({ widget_url: links.widget_url, mobile_url: links.mobile_url });
  }
  async function pair() {
    const { pair_url, expires_in } = await api.post<Pairing>("api/mobile/pair");
    setPairUrl(pair_url);
    startTimer(expires_in);
  }
  async function rotate() {
    if (
      enabled &&
      !(await confirm({
        title: "重新生成链接？",
        message: "旧链接与所有已绑定设备将立即失效，安卓 App 与 iOS 小组件都需要重新设置。",
        confirmText: "重新生成",
      }))
    )
      return;
    await run("rotate", async () => {
      resetLinks(await api.post<DeviceLinks>("api/widget/rotate"));
      await pair();
    });
  }
  async function disable() {
    if (
      !(await confirm({
        title: "停用安卓 App 链接？",
        message: "链接与所有已绑定设备将立即失效，iOS 小组件也会停止同步。",
        confirmText: "停用",
        danger: true,
      }))
    )
      return;
    await run("disable", async () => {
      await api.post("api/widget/disable");
      resetLinks({ mobile_url: null, widget_url: null });
      setNotice("链接已停用。");
    });
  }
  async function revoke(device: Device) {
    if (
      !(await confirm({
        title: "撤销这台设备？",
        message: `“${device.name}”将无法再读取你的课程和个人信息，也无法继续同步课表。若手机丢失，请重新生成链接。`,
        confirmText: "撤销",
        danger: true,
      }))
    )
      return;
    await run(device.id, async () => {
      cancel();
      await api.post(`api/mobile/devices/${encodeURIComponent(device.id)}/revoke`);
      setData((prev) => (prev ? { devices: prev.devices.filter((item) => item.id !== device.id) } : null));
      setNotice("设备已撤销。");
    });
  }

  return (
    <section className="connection-panel">
      <PanelHeading icon={Smartphone} title="安卓 App" subtitle="手机课表、桌面小组件与上课通知" />
      <div className="android-download">
        <div>
          <span className="eyebrow">安卓 App</span>
          <h3>在手机上查看课表</h3>
          <p>新版 App 可直接登录学校账号，课表保存在本机，无需登录本站。旧版 1.x 可使用下方配对功能。</p>
        </div>
        <a className="button primary" href="android/latest.apk">
          <Download />
          下载最新版 App
        </a>
      </div>
      <details className="legacy-pairing" open={enabled}>
        <summary>
          旧版 App 配对与设备管理 <ChevronRight />
        </summary>
        <p className="panel-intro">
          配对后，旧版 App
          可读取你的课程和个人信息，并通过手机网络同步课表。若手机丢失或链接外泄，请重新生成链接。
        </p>
        <div className="button-row">
          {!enabled ? (
            <button className="button primary" disabled={busy} onClick={rotate}>
              {busy ? <Spinner /> : <Plus />}生成配对链接
            </button>
          ) : (
            <>
              <button className="button primary" disabled={busy} onClick={() => run("pair", pair)}>
                {action === "pair" ? <Spinner /> : <Link2 />}绑定新设备
              </button>
              <button className="button secondary" disabled={busy} onClick={rotate}>
                {action === "rotate" ? <Spinner /> : <RefreshCw />}重新生成
              </button>
              <button className="button ghost" disabled={busy} onClick={disable}>
                {action === "disable" && <Spinner />}停用
              </button>
            </>
          )}
        </div>
        {enabled &&
          pairUrl &&
          (seconds > 0 ? (
            <>
              <SecretLink label="安卓配对链接" disabled={busy} value={pairUrl}>
                <a className="button primary" href={pairUrl}>
                  在 App 中打开
                </a>
              </SecretLink>
              <p className="form-notice">配对链接仅可使用一次，剩余 {seconds} 秒。</p>
            </>
          ) : (
            <p role="status" className="form-notice">
              配对链接已过期。需要继续配对时，请点击“绑定新设备”。
            </p>
          ))}
        {enabled && (
          <div className="device-list">
            <div className="button-row">
              <h3>已绑定设备</h3>
              <button className="button small ghost" disabled={loading || busy} onClick={load}>
                {loading ? <Spinner /> : <RefreshCw />}刷新设备
              </button>
            </div>
            {retry}
            {data && !data.devices.length && <p className="panel-intro">暂无已绑定设备</p>}
            {data?.devices.map((device) => (
              <div className="device-item" key={device.id}>
                <span>
                  <Smartphone />
                </span>
                <div>
                  <strong>{device.name}</strong>
                  <p>
                    绑定于 {formatDateTime(device.created_at)} · 最近使用{" "}
                    {formatDateTime(device.last_seen_at)}
                  </p>
                </div>
                <button
                  className="button small ghost"
                  aria-label={`撤销 ${device.name}`}
                  disabled={busy || loading}
                  onClick={() => revoke(device)}
                >
                  {action === device.id ? <Spinner /> : <Trash2 />}撤销
                </button>
              </div>
            ))}
          </div>
        )}
      </details>
      {message}
      <details className="connection-help">
        <summary>安装步骤</summary>
        <ol>
          <li>下载并安装最新版南财课表安卓 App。</li>
          <li>新版可直接登录，旧版通过一次性配对链接绑定。</li>
          <li>在 App 中添加桌面小组件并开启上课通知。</li>
          <li>若通知延迟，请允许 App 自启动和后台运行。</li>
        </ol>
      </details>
    </section>
  );
}
