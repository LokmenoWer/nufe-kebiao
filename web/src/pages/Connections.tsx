import { useEffect, useRef, useState, type KeyboardEvent } from "react";
import { CalendarDays, ChevronRight, Mail, Smartphone, Wifi, PanelsTopLeft } from "lucide-react";
import { PageHeading, useMediaQuery } from "../components/UI";
import { VpnPanel } from "../components/VpnPanel";
import { CalendarPanel } from "./connections/CalendarPanel";
import { EmailPanel } from "./connections/EmailPanel";
import { WidgetPanel } from "./connections/WidgetPanel";
import { AndroidPanel } from "./connections/AndroidPanel";
import type { PanelProps } from "../components/ConnectionUI";

const TABS = [
  ["calendar", "日历订阅", "同步到系统日历", CalendarDays, CalendarPanel],
  ["email", "邮件通知", "变动与异常提醒", Mail, EmailPanel],
  ["widget", "iOS 小组件", "桌面与锁屏课表", PanelsTopLeft, WidgetPanel],
  ["android", "安卓 App", "配对与设备管理", Smartphone, AndroidPanel],
  ["vpn", "学校 VPN", "校外访问教务系统", Wifi, VpnPanel],
] as const;
export type ConnectionTab = (typeof TABS)[number][0];

export function Connections({
  initialTab = "calendar",
  ...props
}: PanelProps & { initialTab?: ConnectionTab }) {
  const [tab, setTab] = useState(initialTab);
  const horizontal = useMediaQuery("(max-width: 900px)");
  const buttons = useRef<Array<HTMLButtonElement | null>>([]);
  const index = TABS.findIndex(([value]) => value === tab);
  const Panel = TABS[index][4];
  useEffect(() => setTab(initialTab), [initialTab]);
  useEffect(() => {
    buttons.current[index]?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }, [index]);

  function handleNavigation(event: KeyboardEvent) {
    const last = TABS.length - 1;
    const next: Record<string, number> = {
      ArrowDown: (index + 1) % TABS.length,
      ArrowRight: (index + 1) % TABS.length,
      ArrowUp: (index + last) % TABS.length,
      ArrowLeft: (index + last) % TABS.length,
      Home: 0,
      End: last,
    };
    const target = next[event.key];
    if (target === undefined) return;
    event.preventDefault();
    setTab(TABS[target][0]);
    buttons.current[target]?.focus();
  }

  return (
    <div className="connections-page">
      <PageHeading
        eyebrow="同步方式"
        title="同步与订阅"
        description="将课表同步到常用设备，管理课程提醒与学校 VPN。"
      />
      <div className="connections-layout">
        <nav
          className="connection-nav"
          role="tablist"
          aria-orientation={horizontal ? "horizontal" : "vertical"}
          aria-label="同步与订阅"
          onKeyDown={handleNavigation}
        >
          {TABS.map(([value, label, description, Icon], i) => (
            <button
              key={value}
              ref={(node) => {
                buttons.current[i] = node;
              }}
              role="tab"
              id={`connection-${value}`}
              aria-selected={tab === value}
              aria-controls="connection-content"
              tabIndex={tab === value ? 0 : -1}
              className={tab === value ? "active" : ""}
              onClick={() => setTab(value)}
            >
              <Icon />
              <span>
                <strong>{label}</strong>
                <small>{description}</small>
              </span>
              <ChevronRight />
            </button>
          ))}
        </nav>
        <div
          id="connection-content"
          role="tabpanel"
          aria-labelledby={`connection-${tab}`}
          className="connection-content"
        >
          <Panel {...props} />
        </div>
      </div>
    </div>
  );
}
