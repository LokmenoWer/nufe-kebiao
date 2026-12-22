import { useState } from "react";
import { CalendarDays, Check, RefreshCw, ShieldCheck, Plus } from "lucide-react";
import { api, withQuery } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { Spinner } from "../../components/UI";
import { PanelHeading, SecretLink, usePanelAction, type PanelProps } from "../../components/ConnectionUI";

const REMINDERS = ["0", "5", "10", "15", "20", "30"];
const STORAGE_KEY = "kebiao.icsAlarm";

function savedReminder() {
  try {
    const value = localStorage.getItem(STORAGE_KEY);
    if (value && REMINDERS.includes(value)) return value;
  } catch {
    /* 浏览器可能禁止存储偏好。 */
  }
  return "0";
}

export function CalendarPanel({ me, onMeChange }: PanelProps) {
  const [alarm, setAlarm] = useState(savedReminder);
  const { confirm } = useFeedback();
  const { run, action, busy, message, setNotice, clear } = usePanelAction();
  const enabled = Boolean(me.ics_url);
  const url = me.ics_url && alarm !== "0" ? withQuery(me.ics_url, { alarm }) : (me.ics_url ?? "");
  const today = new Date();

  function updateAlarm(value: string) {
    clear();
    setAlarm(value);
    if (enabled) setNotice("提醒时间已更新。若已添加订阅，请在日历中换用新链接。");
    try {
      localStorage.setItem(STORAGE_KEY, value);
    } catch {
      /* 当前页面仍可使用。 */
    }
  }

  async function rotate() {
    if (
      enabled &&
      !(await confirm({
        title: "重新生成订阅链接？",
        message: "旧链接将立即失效，请在已订阅的日历中换用新链接。",
        confirmText: "重新生成",
      }))
    )
      return;
    await run("rotate", async () => {
      const { ics_url } = await api.post<{ ics_url: string }>("api/ics/rotate");
      onMeChange({ ics_url });
      setNotice(enabled ? "新链接已生成，旧链接已失效。" : "链接已生成，复制后在日历 App 中添加订阅。");
    });
  }

  async function disable() {
    if (
      !(await confirm({
        title: "停用日历订阅？",
        message: "当前订阅链接会立即失效。",
        confirmText: "停用",
        danger: true,
      }))
    )
      return;
    await run("disable", async () => {
      await api.post("api/ics/disable");
      onMeChange({ ics_url: null });
      setNotice("日历订阅已停用。");
    });
  }

  return (
    <section className="connection-panel">
      <PanelHeading
        icon={CalendarDays}
        title="日历订阅"
        subtitle="在系统日历中查看课程和考试"
        status={enabled ? "已开启" : "未开启"}
        tone={enabled ? "ok" : ""}
      />
      <div className="connection-hero calendar-hero">
        <div className="calendar-sheet" aria-hidden="true">
          <span>{today.toLocaleString("zh-CN", { month: "long" })}</span>
          <strong>{today.getDate()}</strong>
          <i>{today.toLocaleString("zh-CN", { weekday: "long" })}</i>
        </div>
        <div>
          <h3>订阅后自动更新</h3>
          <p>
            支持 Apple 日历、Google 日历、Outlook 和安卓
            ICSx⁵。课程有变动时，更新时间取决于日历应用的刷新频率。
          </p>
          <div>
            <span>
              <Check /> 同步课程安排
            </span>
            <span>
              <Check /> 可设置课前提醒
            </span>
          </div>
        </div>
      </div>
      <label className="field inline-field">
        <span>上课提醒</span>
        <select
          className="select"
          value={alarm}
          disabled={busy}
          onChange={(e) => updateAlarm(e.target.value)}
        >
          {REMINDERS.map((value) => (
            <option key={value} value={value}>
              {value === "0" ? "不提醒" : `提前 ${value} 分钟`}
            </option>
          ))}
        </select>
      </label>
      <SecretLink label="日历订阅链接" disabled={busy} value={url} />
      <p className="form-hint">
        <ShieldCheck /> 持有链接的人可以查看你的课表。请勿公开分享，若已泄露请重新生成。
      </p>
      {message}
      <div className="button-row">
        <button className="button primary" disabled={busy} onClick={rotate}>
          {action === "rotate" ? <Spinner /> : enabled ? <RefreshCw /> : <Plus />}
          {enabled ? "重新生成链接" : "生成订阅链接"}
        </button>
        {enabled && (
          <button className="button ghost" disabled={busy} onClick={disable}>
            {action === "disable" && <Spinner />}停用订阅
          </button>
        )}
      </div>
      <details className="connection-help">
        <summary>如何添加到系统日历？</summary>
        <ol>
          <li>选择课前提醒时间，生成并复制订阅链接。</li>
          <li>在 Apple 日历选择“添加日历订阅”，Google 日历选择“通过网址添加”，Outlook 选择“从 Web 添加”。</li>
          <li>安卓可安装 ICSx⁵，粘贴链接后同步至系统日历。</li>
          <li>iOS 日历可能忽略课前提醒。也可以用 Scriptable 小组件设置本地提醒。</li>
        </ol>
      </details>
    </section>
  );
}
