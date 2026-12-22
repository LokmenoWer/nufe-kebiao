import { Component, lazy, Suspense, useCallback, useEffect, useState, type ReactNode } from "react";
import { AlertCircle, RefreshCw } from "lucide-react";
import { api, ApiError, errorMessage, getCsrfToken, setCsrfToken, setUnauthorizedHandler } from "./api";
import { Login } from "./pages/Login";
import { Logo } from "./components/UI";
import { useFeedback } from "./components/Feedback";
import type { Me } from "./types";

const Workspace = lazy(() => import("./Workspace"));

type Session =
  | { status: "loading" }
  | { status: "signedOut" }
  | { status: "error"; message: string }
  | { status: "ready"; me: Me };

export default function App() {
  const [session, setSession] = useState<Session>({ status: "loading" });
  const [attempt, setAttempt] = useState(0);
  const { toast } = useFeedback();

  const boot = useCallback(() => {
    setSession({ status: "loading" });
    setAttempt((count) => count + 1);
  }, []);
  const signedOut = useCallback(() => {
    setCsrfToken(null);
    setSession({ status: "signedOut" });
  }, []);

  useEffect(() => {
    setUnauthorizedHandler(() => {
      signedOut();
      toast("登录已过期，请重新登录", "info");
    });
    return () => setUnauthorizedHandler(null);
  }, [signedOut, toast]);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    async function load() {
      try {
        const data = await api.get<Me>("api/me", { signal });
        if (signal.aborted) return;
        if (!data?.csrf || !Array.isArray(data.semesters)) throw new Error("无法读取账号信息，请稍后重试");
        setCsrfToken(data.csrf);
        setSession({ status: "ready", me: data });
      } catch (err) {
        if (signal.aborted) return;
        if (err instanceof ApiError && err.status === 401) signedOut();
        else setSession({ status: "error", message: errorMessage(err) });
      }
    }
    void load();
    return () => controller.abort();
  }, [attempt, signedOut]);

  if (session.status === "loading") return <BootScreen />;
  if (session.status === "error") return <Failure message={session.message} retry={boot} />;
  if (session.status === "signedOut") return <Login onSuccess={boot} />;

  const { me } = session;
  const clearCurrent = () => {
    if (getCsrfToken() === me.csrf) signedOut();
  };
  const updateMe = (patch: Partial<Me>) =>
    setSession((current) =>
      current.status === "ready" && current.me.csrf === me.csrf
        ? { status: "ready", me: { ...current.me, ...patch } }
        : current,
    );
  const logout = async (all = false) => {
    try {
      await api.post(all ? "api/logout-all" : "api/logout");
      clearCurrent();
    } catch (err) {
      if (!(err instanceof ApiError && err.status === 401)) toast(errorMessage(err), "error");
    }
  };
  return (
    <WorkspaceBoundary>
      <Suspense fallback={<BootScreen />}>
        <Workspace
          me={me}
          onMeChange={updateMe}
          onLogout={() => logout()}
          onLogoutAll={() => logout(true)}
          onDeleted={clearCurrent}
        />
      </Suspense>
    </WorkspaceBoundary>
  );
}

function BootScreen() {
  return (
    <main className="boot-page" role="status">
      <Logo />
      <div className="boot-animation">
        <span />
        <span />
        <span />
      </div>
      <p>正在整理你的课表…</p>
    </main>
  );
}

function Failure({ message, retry }: { message: string; retry: () => void }) {
  return (
    <main className="fatal-page">
      <Logo />
      <div className="fatal-icon">
        <AlertCircle />
      </div>
      <h1>暂时无法打开南财课表</h1>
      <p role="alert">{message}</p>
      <button className="button primary" onClick={retry}>
        <RefreshCw />
        重新加载
      </button>
    </main>
  );
}

class WorkspaceBoundary extends Component<{ children: ReactNode }> {
  state = { failed: false };
  static getDerivedStateFromError() {
    return { failed: true };
  }
  render() {
    if (this.state.failed)
      return (
        <Failure message="页面加载失败，请检查网络或刷新后再试。" retry={() => window.location.reload()} />
      );
    return this.props.children;
  }
}
