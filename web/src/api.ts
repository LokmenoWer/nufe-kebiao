export class ApiError extends Error {
  status: number;
  body: unknown;

  constructor(message: string, status = 0, body: unknown = null) {
    super(message);
    this.name = "ApiError";
    this.status = status;
    this.body = body;
  }
}

let csrfToken: string | null = null;
let onUnauthorized: (() => void) | null = null;

export function setCsrfToken(token?: string | null) {
  csrfToken = token || null;
}

export function getCsrfToken() {
  return csrfToken;
}

export function setUnauthorizedHandler(handler: (() => void) | null) {
  onUnauthorized = handler;
}

export function errorMessage(error: unknown) {
  return error instanceof Error ? error.message : "操作失败，请稍后再试";
}

function errorDetail(payload: unknown) {
  if (!payload || typeof payload !== "object") return "";
  if ("detail" in payload) {
    const { detail } = payload;
    if (typeof detail === "string") return detail;
    if (Array.isArray(detail)) {
      return detail
        .map((item) => (typeof item?.msg === "string" ? item.msg : ""))
        .filter(Boolean)
        .join("；");
    }
  }
  return "message" in payload && typeof payload.message === "string" ? payload.message : "";
}

const STATUS_MESSAGES: Record<number, string> = {
  400: "请求有误，请检查后重试",
  401: "登录已失效，请重新登录",
  403: "请求被拒绝，请刷新页面后重试",
  404: "没有找到对应数据",
  409: "正在处理中，请稍后再试",
  422: "请求参数不正确",
  429: "操作太频繁，请稍后再试",
  500: "服务暂时不可用，请稍后重试",
  502: "服务暂时不可用，请稍后重试",
  503: "服务暂时不可用，请稍后重试",
};

type Options = { timeoutMs?: number; signal?: AbortSignal };
type RequestOptions = Options & { method?: string; body?: unknown };

export async function request<T = unknown>(path: string, options: RequestOptions = {}): Promise<T> {
  const { method = "GET", signal, body } = options;
  const token = csrfToken;
  const headers: Record<string, string> = { Accept: "application/json" };
  if (body !== undefined) headers["Content-Type"] = "application/json";
  if (token && method !== "GET") headers["X-CSRF-Token"] = token;

  const controller = new AbortController();
  const abort = () => controller.abort();
  signal?.throwIfAborted();
  signal?.addEventListener("abort", abort, { once: true });
  const timer = setTimeout(abort, options.timeoutMs ?? (method === "GET" ? 25_000 : 120_000));
  let response: Response;
  let text: string;
  try {
    response = await fetch(path, {
      method,
      headers,
      credentials: "same-origin",
      signal: controller.signal,
      cache: "no-store",
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    // The response headers can arrive long before the body has finished downloading.
    text = await response.text();
  } catch {
    if (signal?.aborted) throw new DOMException("已取消", "AbortError");
    if (controller.signal.aborted) throw new ApiError("请求超时，请稍后重试");
    throw new ApiError("网络连接失败，请检查网络后重试");
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener("abort", abort);
  }

  signal?.throwIfAborted();
  let payload: unknown = null;
  try {
    if (text) payload = JSON.parse(text);
  } catch {
    if (response.ok) throw new ApiError("服务返回的数据格式异常，请稍后重试", response.status);
  }
  if (!response.ok) {
    // A delayed 401 from an earlier session must never log out a newer session.
    if (response.status === 401 && token && token === csrfToken) {
      setCsrfToken(null);
      onUnauthorized?.();
    }
    throw new ApiError(
      errorDetail(payload) || STATUS_MESSAGES[response.status] || `请求失败（${response.status}）`,
      response.status,
      payload,
    );
  }
  return payload as T;
}

export const api = {
  get: <T = unknown>(path: string, options?: Options) => request<T>(path, options),
  post: <T = unknown>(path: string, body: unknown = {}, options?: Options) =>
    request<T>(path, { ...options, method: "POST", body }),
  put: <T = unknown>(path: string, body: unknown = {}, options?: Options) =>
    request<T>(path, { ...options, method: "PUT", body }),
  delete: <T = unknown>(path: string) => request<T>(path, { method: "DELETE" }),
};

export function withQuery(path: string, params: Record<string, string | number | null | undefined>) {
  const fragmentIndex = path.indexOf("#");
  const base = fragmentIndex < 0 ? path : path.slice(0, fragmentIndex);
  const fragment = path.slice(base.length);
  const separator = base.indexOf("?");
  const query = new URLSearchParams(separator < 0 ? "" : base.slice(separator + 1));
  for (const [key, value] of Object.entries(params)) {
    if (value !== null && value !== undefined && value !== "") query.set(key, String(value));
  }
  return (separator < 0 ? base : base.slice(0, separator)) + (query.size ? "?" + query : "") + fragment;
}
