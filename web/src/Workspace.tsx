import { lazy, Suspense, useEffect, useRef, useState } from "react";
import { CalendarRange, ChevronRight, Cloud, GraduationCap, Menu, Settings2, X, Zap } from "lucide-react";
import {
  Logo,
  OpenSourceCard,
  Spinner,
  StyleSwitcher,
  ThemeToggle,
  cx,
  useMediaQuery,
} from "./components/UI";
import { LiquidGlass } from "./components/LiquidGlass";
import { SchoolReauth } from "./pages/academic/resource";
import { Schedule } from "./pages/Schedule";
import type { ConnectionTab } from "./pages/Connections";
import type { Me, Page } from "./types";

const Academic = lazy(() => import("./pages/Academic").then((m) => ({ default: m.Academic })));
const Selection = lazy(() => import("./pages/Selection").then((m) => ({ default: m.Selection })));
const Connections = lazy(() => import("./pages/Connections").then((m) => ({ default: m.Connections })));
const Settings = lazy(() => import("./pages/Settings").then((m) => ({ default: m.Settings })));

const NAV = [
  ["schedule", "我的课表", "课表", CalendarRange],
  ["academic", "学习助手", "学习", GraduationCap],
  ["selection", "自动抢课", "抢课", Zap],
  ["connections", "同步与订阅", "同步", Cloud],
  ["settings", "设置", "设置", Settings2],
] as const;

type WorkspaceProps = {
  me: Me;
  onMeChange: (patch: Partial<Me>) => void;
  onLogout: () => void;
  onLogoutAll: () => void;
  onDeleted: () => void;
};

export default function Workspace({ me, onMeChange, onLogout, onLogoutAll, onDeleted }: WorkspaceProps) {
  const [page, setPage] = useState<Page>("schedule");
  const [connectionTab, setConnectionTab] = useState<ConnectionTab>("calendar");
  const [menu, setMenu] = useState(false);
  const compact = useMediaQuery("(max-width: 800px)");
  const open = compact && menu;
  const scrollArea = useRef<HTMLDivElement>(null);
  const menuToggle = useRef<HTMLButtonElement>(null);
  const menuClose = useRef<HTMLButtonElement>(null);
  const title = NAV.find(([id]) => id === page)?.[1];
  const semester = me.semesters.find((item) => item.id === me.current_semester_id)?.name || "本学期";
  const avatar = (me.name || "同学").slice(-2);

  useEffect(() => {
    if (page !== "schedule") document.title = `${title} · 南财课表`;
  }, [page, title]);
  useEffect(() => {
    if (!compact) setMenu(false);
  }, [compact]);
  useEffect(() => {
    if (!open) return;
    const toggle = menuToggle.current;
    menuClose.current?.focus();
    const close = (event: KeyboardEvent) => {
      if (event.key === "Escape") setMenu(false);
    };
    document.addEventListener("keydown", close);
    return () => {
      document.removeEventListener("keydown", close);
      toggle?.focus();
    };
  }, [open]);

  function navigate(next: Page, tab: ConnectionTab = "calendar") {
    if (next === "connections") setConnectionTab(tab);
    setMenu(false);
    setPage(next);
    scrollArea.current?.scrollTo({ top: 0, behavior: "instant" });
  }

  return (
    <div className="app-shell">
      <aside
        id="main-sidebar"
        className={cx("sidebar", open && "mobile-open")}
        inert={compact && !open}
        role={open ? "dialog" : undefined}
        aria-modal={open || undefined}
        aria-label="导航"
      >
        <div className="sidebar-head">
          <Logo />
          <button
            className="icon-button mobile-close"
            ref={menuClose}
            onClick={() => setMenu(false)}
            aria-label="关闭导航"
          >
            <X />
          </button>
        </div>
        <div className="sidebar-semester">
          <span>当前学期</span>
          <strong>{semester}</strong>
        </div>
        <nav className="main-nav" aria-label="主导航">
          {NAV.map(([id, label, , Icon]) => (
            <button
              key={id}
              className={page === id ? "active" : ""}
              aria-current={page === id ? "page" : undefined}
              onClick={() => navigate(id)}
            >
              <span className="nav-icon">
                <Icon />
              </span>
              <strong>{label}</strong>
              <ChevronRight className="nav-chevron" />
            </button>
          ))}
        </nav>
        <OpenSourceCard className="sidebar-source" />
        <button className="sidebar-profile" onClick={() => navigate("settings")}>
          <span className="avatar">{avatar}</span>
          <span>
            <strong>{me.name || "已登录"}</strong>
            <small>{me.student_id}</small>
          </span>
          <Settings2 />
        </button>
      </aside>
      {open && (
        <button
          className="sidebar-scrim"
          aria-label="关闭侧栏"
          tabIndex={-1}
          onClick={() => setMenu(false)}
        />
      )}
      <div className="workspace" inert={open}>
        <header className="topbar">
          <div className="topbar-left">
            <button
              className="icon-button mobile-menu"
              ref={menuToggle}
              onClick={() => setMenu(true)}
              aria-label="打开导航"
              aria-expanded={open}
              aria-controls="main-sidebar"
            >
              <Menu />
            </button>
            <span className="topbar-title">{title}</span>
          </div>
          <div className="topbar-actions">
            <span className="sync-badge">
              <i className={me.status} />
              {me.status === "ok" ? "教务已连接" : "同步需处理"}
            </span>
            <StyleSwitcher />
            <ThemeToggle />
            <button className="topbar-avatar" onClick={() => navigate("settings")} aria-label="账号与设置">
              {avatar}
            </button>
          </div>
        </header>
        <div className="workspace-scroll" ref={scrollArea}>
          <main className="main-content" key={page}>
            <Suspense
              fallback={
                <div className="center-loading">
                  <Spinner />
                  正在加载{title}…
                </div>
              }
            >
              <SchoolReauth.Provider value={onLogout}>
                {page === "schedule" && <Schedule me={me} onMeChange={onMeChange} onReauth={onLogout} />}
                {page === "academic" && <Academic me={me} />}
              </SchoolReauth.Provider>
              {page === "selection" && <Selection me={me} onOpenVpn={() => navigate("connections", "vpn")} />}
              {page === "connections" && (
                <Connections me={me} onMeChange={onMeChange} initialTab={connectionTab} />
              )}
              {page === "settings" && (
                <Settings
                  me={me}
                  onMeChange={onMeChange}
                  onLogout={onLogout}
                  onLogoutAll={onLogoutAll}
                  onDeleted={onDeleted}
                />
              )}
            </Suspense>
          </main>
          <footer className="app-footer">
            课表数据来自南京财经大学教务系统。如有出入，请以教务系统为准。
          </footer>
        </div>
      </div>
      {compact && (
        <LiquidGlass className="mobile-glass-nav" radius={28} inert={open}>
          <nav className="mobile-bottom-nav" aria-label="移动端导航">
            {NAV.map(([id, , short, Icon]) => (
              <button
                key={id}
                className={page === id ? "active" : ""}
                aria-current={page === id ? "page" : undefined}
                onClick={() => navigate(id)}
              >
                <Icon />
                <span>{short}</span>
              </button>
            ))}
          </nav>
        </LiquidGlass>
      )}
    </div>
  );
}
