import { useState } from "react";
import { Copy, ExternalLink, Plus, RefreshCw, ShieldCheck, Smartphone } from "lucide-react";
import { api } from "../../api";
import {
  PanelHeading,
  usePanelAction,
  type DeviceLinks,
  type PanelProps,
} from "../../components/ConnectionUI";
import { useFeedback } from "../../components/Feedback";
import { Spinner, Toggle } from "../../components/UI";

async function downloadScript() {
  const controller = new AbortController();
  const timer = window.setTimeout(() => controller.abort(), 25_000);
  try {
    const response = await fetch("api/widget/script", {
      credentials: "same-origin",
      cache: "no-store",
      signal: controller.signal,
    });
    if (response.status === 404) throw new Error("请先生成小组件链接");
    if (response.status === 401) throw new Error("登录已过期，请重新登录");
    if (!response.ok) throw new Error("获取脚本失败，请稍后重试");
    return await response.text();
  } catch (err) {
    if (controller.signal.aborted) throw new Error("获取脚本超时，请稍后重试");
    if (err instanceof TypeError) throw new Error("无法获取脚本，请检查网络连接");
    throw err;
  } finally {
    window.clearTimeout(timer);
  }
}

export function WidgetPanel({ me, onMeChange }: PanelProps) {
  const [manual, setManual] = useState<{ url: string; script: string } | null>(null);
  const { confirm } = useFeedback();
  const { run, action, busy, message, setNotice } = usePanelAction();
  const enabled = Boolean(me.widget_url);

  async function rotate() {
    if (
      enabled &&
      !(await confirm({
        title: "重新生成小组件链接？",
        message: "旧链接将立即失效，iOS 小组件需重新复制脚本，共用凭证的安卓 App 也需重新配对。",
        confirmText: "重新生成",
      }))
    )
      return;
    await run("rotate", async () => {
      const { widget_url, mobile_url } = await api.post<DeviceLinks>("api/widget/rotate");
      setManual(null);
      onMeChange({ widget_url, mobile_url });
      setNotice(enabled ? "新链接已生成，请重新复制脚本。" : "链接已生成，下一步请复制脚本。");
    });
  }
  async function disable() {
    if (
      !(await confirm({
        title: "停用桌面小组件？",
        message: "链接将立即失效，iOS 小组件与已配对的安卓 App 均会停止同步。",
        confirmText: "停用",
        danger: true,
      }))
    )
      return;
    await run("disable", async () => {
      await api.post("api/widget/disable");
      setManual(null);
      onMeChange({ widget_url: null, mobile_url: null });
      setNotice("小组件链接已停用。");
    });
  }
  function copyScript() {
    const url = me.widget_url;
    if (!url) return;
    void run("copy", async () => {
      setManual(null);
      const pending = downloadScript();
      try {
        // Safari requires the write to begin inside the click handler, before awaiting the request.
        if (typeof ClipboardItem !== "undefined" && navigator.clipboard?.write) {
          const content = pending.then((text) => new Blob([text], { type: "text/plain" }));
          await navigator.clipboard.write([new ClipboardItem({ "text/plain": content })]);
        } else {
          const script = await pending;
          await navigator.clipboard.writeText(script);
        }
        setNotice("脚本已复制，请前往 Scriptable 新建脚本并粘贴。");
      } catch {
        const script = await pending;
        setManual({ url, script });
        setNotice("浏览器未允许自动复制。请选择下方脚本并手动复制。");
      }
    });
  }
  function toggleFetch(enabled: boolean) {
    void run("fetch", async () => {
      const { widget_fetch } = await api.post<{ widget_fetch: boolean }>("api/widget/fetch-pref", {
        enabled,
      });
      onMeChange({ widget_fetch });
      setNotice(widget_fetch ? "手机将优先使用自己的网络同步课表。" : "课表将由本站同步。");
    });
  }

  return (
    <section className="connection-panel">
      <PanelHeading
        icon={Smartphone}
        title="iOS 桌面小组件"
        subtitle="不用打开网页，也能看到下一节课"
        status={enabled ? "已开启" : "未开启"}
        tone={enabled ? "ok" : ""}
      />
      <div className="widget-preview">
        <div className="phone-widget" aria-hidden="true">
          <span>
            南财课表 <small>示例</small>
          </span>
          <strong>下一节 · 微观经济学</strong>
          <p>10:05 — 11:30</p>
          <p>博文楼 205</p>
          <i>课前 15 分钟提醒</i>
        </div>
        <div>
          <h3>查看今天、明天和本周课程</h3>
          <p>通过 Scriptable 在 iPhone 或 iPad 桌面与锁屏展示课程，设置自动更新和课前通知。</p>
          <a href="https://apps.apple.com/cn/app/scriptable/id1405459188" target="_blank" rel="noreferrer">
            下载 Scriptable <ExternalLink />
          </a>
        </div>
      </div>
      <div className="button-row">
        {!enabled ? (
          <button className="button primary" disabled={busy} onClick={rotate}>
            {busy ? <Spinner /> : <Plus />}生成小组件链接
          </button>
        ) : (
          <>
            <button className="button primary" disabled={busy} onClick={copyScript}>
              {action === "copy" ? <Spinner /> : <Copy />}复制脚本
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
      {enabled && (
        <Toggle
          disabled={busy}
          checked={me.widget_fetch !== false}
          onChange={toggleFetch}
          label="优先使用手机网络获取课表"
          description="手机获取失败时自动改用本站同步，设置同时应用于 iOS 和安卓"
        />
      )}
      {message}
      {manual && manual.url === me.widget_url && (
        <textarea
          className="manual-copy"
          readOnly
          value={manual.script}
          onFocus={(e) => e.currentTarget.select()}
          aria-label="小组件脚本，手动全选复制"
        />
      )}
      <p className="form-hint">
        <ShieldCheck /> 脚本包含课表访问凭证，请勿转发。如已泄露，请重新生成链接。
      </p>
      <details className="connection-help">
        <summary>安装与使用步骤</summary>
        <ol>
          <li>安装 Scriptable 并复制脚本，在 Scriptable 右上角点 ＋，粘贴并保存。</li>
          <li>长按手机桌面，点 ＋，选择 Scriptable 并添加合适尺寸的小组件。</li>
          <li>
            编辑小组件，在 Script 中选择刚保存的脚本。Parameter 可填
            today（今天）、tomorrow（明天）、week（本周）或 full（完整课表）。
          </li>
          <li>在参数后加数字可设置提前提醒分钟数。today 15 表示提前 15 分钟，today 0 表示不提醒。</li>
          <li>首次运行请允许通知权限。课程有变动时，再次运行脚本可更新提醒。</li>
        </ol>
      </details>
    </section>
  );
}
