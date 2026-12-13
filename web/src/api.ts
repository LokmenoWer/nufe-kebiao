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

export function setUnauthorizedHandler(handler: () => void) {
  onUnauthorized = handler;
}

function errorDetail(payload: any) {
  if (typeof payload?.detail === "string") return payload.detail;
  if (Array.isArray(payload?.detail)) return payload.detail.map((item: any) => item?.msg).filter(Boolean).join("；");
  return payload?.message || "";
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

export async function request<T = any>(path: string, options: { method?: string; body?: unknown; timeoutMs?: number } = {}): Promise<T> {
  const method = options.method || "GET";
  const headers: Record<string, string> = { Accept: "application/json" };
  if (options.body !== undefined) headers["Content-Type"] = "application/json";
  if (csrfToken && method !== "GET") headers["X-CSRF-Token"] = csrfToken;
  const controller = new AbortController();
  const timer = window.setTimeout(() => controller.abort(), options.timeoutMs ?? (method === "GET" ? 25_000 : 120_000));
  let response: Response;
  try {
    response = await fetch(path, {
      method,
      headers,
      credentials: "same-origin",
      signal: controller.signal,
      cache: "no-store",
      body: options.body === undefined ? undefined : JSON.stringify(options.body),
    });
  } catch (error) {
    if ((error as Error)?.name === "AbortError") throw new ApiError("请求超时，请稍后重试");
    throw new ApiError("网络连接失败，请检查网络后重试");
  } finally {
    window.clearTimeout(timer);
  }
  const text = await response.text();
  let payload: any = null;
  try { payload = text ? JSON.parse(text) : null; } catch { payload = null; }
  if (!response.ok) {
    if (response.status === 401 && csrfToken) {
      setCsrfToken(null);
      onUnauthorized?.();
    }
    throw new ApiError(errorDetail(payload) || STATUS_MESSAGES[response.status] || `请求失败（${response.status}）`, response.status, payload);
  }
  return payload as T;
}

export const api = {
  get: <T = any>(path: string) => request<T>(path),
  post: <T = any>(path: string, body: unknown = {}) => request<T>(path, { method: "POST", body }),
  put: <T = any>(path: string, body: unknown = {}) => request<T>(path, { method: "PUT", body }),
  delete: <T = any>(path: string) => request<T>(path, { method: "DELETE" }),
};

export function withQuery(path: string, params: Record<string, string | number | null | undefined>) {
  const query = new URLSearchParams();
  Object.entries(params).forEach(([key, value]) => {
    if (value !== null && value !== undefined && value !== "") query.set(key, String(value));
  });
  const tail = query.toString();
  return tail ? `${path}?${tail}` : path;
}
