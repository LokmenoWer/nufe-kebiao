import { useCallback, useEffect, useState } from "react";
import { AlertCircle, CalendarRange, ChevronRight, Cloud, Github, Grid2X2, Menu, Moon, RefreshCw, Settings2, Sun, X, Zap } from "lucide-react";
import { api, setCsrfToken, setUnauthorizedHandler } from "./api";
import { Login } from "./pages/Login";
import { Schedule } from "./pages/Schedule";
import { Selection } from "./pages/Selection";
import { Connections, type ConnectionTab } from "./pages/Connections";
import { Settings } from "./pages/Settings";
import { Logo, REPO_URL, Spinner, StyleSwitcher, cx } from "./components/UI";
import { useFeedback } from "./components/Feedback";
import { useTheme } from "./theme";
import type { Me, Page } from "./types";

const NAV = [
  ["schedule", "我的课表", "一周安排", CalendarRange],
  ["selection", "自动抢课", "志愿与计划", Zap],
  ["connections", "同步与订阅", "连接你的设备", Cloud],
  ["settings", "设置", "账号与外观", Settings2],
] as const;
const TITLES: Record<Page, string> = { schedule: "我的课表", selection: "自动抢课", connections: "同步与订阅", settings: "设置与账号" };

export default function App() {
  const [me, setMe] = useState<Me | null>(null);
  const [booting, setBooting] = useState(true);
  const [fatal, setFatal] = useState("");
  const { toast } = useFeedback();

  const boot = useCallback(async () => {
    setBooting(true); setFatal("");
    try { const data = await api.get<Me>("api/me"); setCsrfToken(data.csrf); setMe(data); }
    catch (err) { if ((err as any).status === 401) setMe(null); else setFatal((err as Error).message); }
    finally { setBooting(false); }
  }, []);

  useEffect(() => { void boot(); }, [boot]);
  useEffect(() => { setUnauthorizedHandler(() => { setMe(null); setCsrfToken(null); toast("登录已过期，请重新登录", "info"); }); }, [toast]);

  const logout = async (all = false) => {
    try { await api.post(all ? "api/logout-all" : "api/logout"); }
    catch (err) { if ((err as any).status !== 401) return toast((err as Error).message, "error"); }
    setMe(null); setCsrfToken(null);
  };

  if (booting) return <BootScreen />;
  if (fatal) return <main className="fatal-page"><Logo /><div className="fatal-icon"><AlertCircle /></div><h1>暂时无法连接</h1><p>{fatal}</p><button className="button primary" onClick={boot}><RefreshCw /> 重新连接</button><footer>南财课表 · 非官方开源工具</footer></main>;
  if (!me) return <Login onSuccess={() => boot()} />;
  return <Workspace me={me} onMeChange={setMe} onLogout={() => logout()} onLogoutAll={() => logout(true)} onDeleted={() => { setMe(null); setCsrfToken(null); }} onReauth={() => logout()} />;
}

function BootScreen() {
  return <main className="boot-page"><Logo /><div className="boot-animation"><span /><span /><span /></div><p>正在整理你的课表…</p></main>;
}

function Workspace({ me, onMeChange, onLogout, onLogoutAll, onDeleted, onReauth }: { me: Me; onMeChange: (me: Me) => void; onLogout: () => void; onLogoutAll: () => void; onDeleted: () => void; onReauth: () => void }) {
  const [page, setPage] = useState<Page>("schedule");
  const [connectionTab, setConnectionTab] = useState<ConnectionTab>("calendar");
  const [mobileMenu, setMobileMenu] = useState(false);
  const { resolved, setMode } = useTheme();
  const { toast } = useFeedback();

  const openVpn = () => { setConnectionTab("vpn"); setPage("connections"); };
  const navigate = (next: Page) => { setPage(next); setMobileMenu(false); window.scrollTo({ top: 0, behavior: "smooth" }); };

  return <div className="app-shell">
    <aside className={cx("sidebar", mobileMenu && "mobile-open")}>
      <div className="sidebar-head"><Logo /><button className="icon-button mobile-close" onClick={() => setMobileMenu(false)} aria-label="关闭导航"><X /></button></div>
      <div className="sidebar-semester"><span>当前学期</span><strong>{me.semesters.find((item) => item.id === me.current_semester_id)?.name || "本学期"}</strong><i>已连接教务系统</i></div>
      <nav className="main-nav" aria-label="主导航"><span className="nav-label">学习与日常</span>{NAV.slice(0, 3).map(([value, label, sub, Icon]) => <button key={value} className={page === value ? "active" : ""} onClick={() => navigate(value)}><span className="nav-icon"><Icon /></span><span><strong>{label}</strong><small>{sub}</small></span>{page === value && <i />}</button>)}<span className="nav-label second">偏好与管理</span>{NAV.slice(3).map(([value, label, sub, Icon]) => <button key={value} className={page === value ? "active" : ""} onClick={() => navigate(value)}><span className="nav-icon"><Icon /></span><span><strong>{label}</strong><small>{sub}</small></span>{page === value && <i />}</button>)}</nav>
      <div className="sidebar-doodle" aria-hidden="true"><svg viewBox="0 0 180 90" fill="none"><path d="M7 72c30-53 56 9 91-34 16-20 40-24 69-12M151 15l18 10-10 17" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /><path d="M24 24c7-12 20-10 24 0-8 5-17 5-24 0Z" stroke="currentColor" strokeWidth="2" /></svg><span>把日子过成<br />自己喜欢的样子</span></div>
      <button className="sidebar-profile" onClick={() => navigate("settings")}><span className="avatar">{(me.name || "同学").slice(-2)}</span><span><strong>{me.name || "已登录"}</strong><small>{me.student_id}</small></span><ChevronRight /></button>
    </aside>
    {mobileMenu && <button className="sidebar-scrim" aria-label="关闭导航" onClick={() => setMobileMenu(false)} />}
    <div className="workspace">
      <header className="topbar"><div className="topbar-left"><button className="icon-button mobile-menu" onClick={() => setMobileMenu(true)} aria-label="打开导航"><Menu /></button><span className="topbar-brand"><Logo compact /></span><span className="breadcrumb">南财课表 <ChevronRight /> <strong>{TITLES[page]}</strong></span></div><div className="topbar-actions"><span className="sync-badge"><i className={me.status} />{me.status === "ok" ? "教务已连接" : "同步需处理"}</span><StyleSwitcher /><button className="icon-button theme-toggle" onClick={() => setMode(resolved === "dark" ? "light" : "dark")} aria-label={resolved === "dark" ? "切换到浅色" : "切换到深色"}>{resolved === "dark" ? <Sun /> : <Moon />}</button><button className="topbar-avatar" onClick={() => navigate("settings")} aria-label="账号与设置">{(me.name || "同学").slice(-2)}</button></div></header>
      <main className="main-content" key={page}>
        {page === "schedule" && <Schedule me={me} onMeChange={onMeChange} onReauth={onReauth} />}
        {page === "selection" && <Selection me={me} onOpenVpn={openVpn} />}
        {page === "connections" && <Connections me={me} onMeChange={onMeChange} initialTab={connectionTab} />}
        {page === "settings" && <Settings me={me} onMeChange={onMeChange} onLogout={onLogout} onLogoutAll={onLogoutAll} onDeleted={onDeleted} />}
      </main>
      <footer className="app-footer"><span>南财课表 · 非官方第三方工具</span><span>数据来自南京财经大学教务系统</span><a href={REPO_URL} target="_blank" rel="noreferrer"><Github /> 开源 · GPL-3.0</a></footer>
    </div>
    <nav className="mobile-bottom-nav" aria-label="移动端导航">{NAV.map(([value, label, , Icon]) => <button key={value} className={page === value ? "active" : ""} onClick={() => navigate(value)}><Icon /><span>{label === "同步与订阅" ? "同步" : label === "自动抢课" ? "抢课" : label === "我的课表" ? "课表" : label}</span></button>)}</nav>
  </div>;
}
