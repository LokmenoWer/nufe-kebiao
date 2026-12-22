import { useCallback, useEffect, useRef, useState } from "react";
import { api, errorMessage } from "../api";

type Result<T> = { data?: T; pending: boolean; error?: string };
export type ApiResource<T> = Result<T> & { refresh: () => void; retry: () => void };
type Options<T> = { refreshPath?: string; validate?: (data: T) => boolean };

/** Keep the last successful result during refresh, but never across queries or after unmount. */
export function useApiResource<T>(
  path: string,
  { refreshPath = path, validate }: Options<T> = {},
): ApiResource<T> {
  const [result, setResult] = useState<Result<T> & { path: string }>({ path, pending: true });
  const active = useRef<AbortController | null>(null);

  const load = useCallback(
    async (force = false) => {
      active.current?.abort();
      const controller = new AbortController();
      active.current = controller;
      const { signal } = controller;
      setResult((prev) => ({ path, pending: true, data: prev.path === path ? prev.data : undefined }));
      try {
        const url = force ? refreshPath : path;
        const data = await api.get<T>(url, { signal });
        if (data == null || (validate && !validate(data))) {
          throw new Error("返回的数据格式异常，请重试");
        }
        if (!signal.aborted) setResult({ path, pending: false, data });
      } catch (error) {
        if (!signal.aborted) setResult((prev) => ({ ...prev, pending: false, error: errorMessage(error) }));
      }
    },
    [path, refreshPath, validate],
  );

  useEffect(() => {
    void load();
    return () => active.current?.abort();
  }, [load]);

  const current = result.path === path ? result : { pending: true };
  return { ...current, refresh: () => void load(true), retry: () => void load() };
}
