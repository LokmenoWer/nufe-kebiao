import { useCallback, useEffect, useRef, useState } from "react";
import { api, ApiError, errorMessage } from "../../api";
import { mergeLoginResult } from "../../lib/login.js";
import type { LoginResult } from "../../types";

type Mode = "pwd" | "qr";
type Credentials = { student_id: string; password: string; remember_password: boolean };

export function useLogin(onSuccess: (csrf: string) => void) {
  const [mode, setMode] = useState<Mode>("pwd");
  const [result, setResult] = useState<LoginResult | null>(null);
  const [studentId, setStudentId] = useState("");
  const [remember, setRemember] = useState(false);
  const [keepLogin, setKeepLogin] = useState(true);
  const [agree, setAgree] = useState(false);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const active = useRef<AbortController | null>(null);
  const flowId = result?.flow_id;

  const accept = useCallback(
    (next: LoginResult) => {
      if (next.ok && next.csrf) {
        onSuccess(next.csrf);
        return;
      }
      if (!next.need || !next.flow_id) throw new Error("登录状态不完整，请重新登录");
      setResult((current) => mergeLoginResult(current, next));
      setError(next.error || "");
    },
    [onSuccess],
  );

  useEffect(() => () => active.current?.abort(), []);

  // Only one manual action can advance a flow at a time. Polling has a separate lifetime.
  async function run(action: (signal: AbortSignal) => Promise<void>) {
    if (active.current) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true);
    setError("");
    try {
      await action(controller.signal);
    } catch (err) {
      if (!controller.signal.aborted) setError(errorMessage(err));
    } finally {
      if (active.current === controller) {
        active.current = null;
        setBusy(false);
      }
    }
  }

  function cancel(nextMode: Mode) {
    active.current?.abort();
    active.current = null;
    setBusy(false);
    if (flowId)
      void api.post("api/login/cancel", { flow_id: flowId }).catch(() => {
        /* expires server-side */
      });
    setResult(null);
    setError("");
    setMode(nextMode);
  }

  function start(credentials?: Credentials) {
    if (!agree) return setError("请先阅读并勾选下方的使用说明");
    const path = credentials ? "api/login" : "api/login/qr/start";
    const body = { ...credentials, agree_terms: agree, keep_login: keepLogin };
    return run(async (signal) => accept(await api.post<LoginResult>(path, body, { signal })));
  }

  function advance(
    step: "captcha" | "slider" | "sms/verify" | "qr/refresh",
    fields: Record<string, unknown> = {},
  ) {
    return run(async (signal) =>
      accept(await api.post<LoginResult>("api/login/" + step, { flow_id: flowId, ...fields }, { signal })),
    );
  }

  // Image endpoints return only the replacement challenge, never a new step or flow ID.
  function replaceImage(step: "captcha-image" | "slider/refresh") {
    return run(async (signal) => {
      const update = await api.post<Pick<LoginResult, "captcha_image" | "slider">>(
        "api/login/" + step,
        { flow_id: flowId },
        { signal },
      );
      setResult((current) => current && { ...current, ...update });
    });
  }

  useEffect(() => {
    if (
      mode !== "qr" ||
      result?.need !== "qr" ||
      !flowId ||
      !result.qr_image ||
      result.qr_status === "expired" ||
      busy
    )
      return;
    const controller = new AbortController();
    const { signal } = controller;
    let timer: number;
    let inFlight = false;
    function schedule(delay: number) {
      window.clearTimeout(timer);
      if (!signal.aborted && !document.hidden) timer = window.setTimeout(poll, delay);
    }
    async function poll() {
      if (inFlight || document.hidden || signal.aborted) return;
      inFlight = true;
      try {
        const next = await api.post<LoginResult>("api/login/qr/poll", { flow_id: flowId }, { signal });
        if (!signal.aborted) accept(next);
      } catch (err) {
        if (signal.aborted) return;
        setError(errorMessage(err));
        if (err instanceof ApiError && err.status === 400) setResult(null);
        else schedule(5000);
      } finally {
        inFlight = false;
      }
    }
    const resume = () => schedule(0);
    document.addEventListener("visibilitychange", resume);
    schedule(result.qr_status === "confirmed" ? 1000 : 2000);
    return () => {
      controller.abort();
      window.clearTimeout(timer);
      document.removeEventListener("visibilitychange", resume);
    };
  }, [mode, result, flowId, busy, accept]);

  return {
    mode,
    result,
    studentId,
    setStudentId,
    remember,
    setRemember,
    keepLogin,
    setKeepLogin,
    agree,
    setAgree,
    error,
    setError,
    busy,
    start,
    cancel,
    advance,
    replaceImage,
    run,
  };
}

export type LoginFlow = ReturnType<typeof useLogin>;
