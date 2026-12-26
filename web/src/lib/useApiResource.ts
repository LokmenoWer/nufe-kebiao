import { useCallback, useEffect, useRef, useState } from "react";
import { api, ApiError, errorMessage } from "../api";

type Result<T> = { data?: T; pending: boolean; error?: string; errorStatus?: number };
export type ApiResource<T> = Result<T> & { refresh: () => void; retry: () => void };
type Options<T> = { refreshPath?: string; validate?: (data: T) => boolean; timeoutMs?: number };

/** A null path waits for user input. Keep the last successful result only during refresh of the same query. */
export function useApiResource<T>(
  path: string | null,
  { refreshPath, validate, timeoutMs }: Options<T> = {},
): ApiResource<T> {
  const [result, setResult] = useState<Result<T> & { path: string | null }>({ path, pending: path != null });
  const active = useRef<AbortController | null>(null);

  const load = useCallback(
    async (force = false) => {
      active.current?.abort();
      if (path == null) {
        setResult({ path, pending: false });
        return;
      }
      const controller = new AbortController();
      active.current = controller;
      const { signal } = controller;
      setResult((prev) => ({ path, pending: true, data: prev.path === path ? prev.data : undefined }));
      try {
        const url = force && refreshPath ? refreshPath : path;
        const data = await api.get<T>(url, { signal, timeoutMs });
        if (data == null || (validate && !validate(data))) {
          throw new Error("返回的数据格式异常，请重试");
        }
        if (!signal.aborted) setResult({ path, pending: false, data });
      } catch (error) {
        if (!signal.aborted)
          setResult((prev) => ({
            ...prev,
            pending: false,
            error: errorMessage(error),
            errorStatus: error instanceof ApiError ? error.status : undefined,
          }));
      }
    },
    [path, refreshPath, validate, timeoutMs],
  );

  useEffect(() => {
    // Skip an effect that was already disposed (including React's development-mode remount).
    let activeEffect = true;
    queueMicrotask(() => {
      if (activeEffect) void load();
    });
    return () => {
      activeEffect = false;
      active.current?.abort();
    };
  }, [load]);

  const current = result.path === path ? result : { pending: path != null };
  return { ...current, refresh: () => void load(true), retry: () => void load() };
}
