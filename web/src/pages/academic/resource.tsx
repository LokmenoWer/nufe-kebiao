import { createContext, useContext, type ReactNode } from "react";
import { AlertCircle, RefreshCw } from "lucide-react";
import { withQuery } from "../../api";
import { EmptyState, Spinner } from "../../components/UI";
import { useApiResource, type ApiResource } from "../../lib/useApiResource";
import { formatDateTime } from "../../lib/time.js";
import type { Me } from "../../types";

export const SchoolReauth = createContext<(() => void) | null>(null);

type CacheInfo = { cached?: boolean; stale?: boolean; fetched_at?: number };
type Resource<T> = ApiResource<T & CacheInfo>;

function validResult(data: unknown): boolean {
  return !!data && typeof data === "object" && !Array.isArray(data) && Object.keys(data).length > 0;
}

export function useResource<T>(path: string): Resource<T> {
  return useApiResource<T & CacheInfo>(path, {
    refreshPath: withQuery(path, { refresh: 1 }),
    validate: validResult,
  });
}

export function Refresh({
  resource,
  label = "刷新",
}: {
  resource: Pick<Resource<unknown>, "pending" | "refresh">;
  label?: string;
}) {
  return (
    <button className="button secondary" onClick={resource.refresh} disabled={resource.pending}>
      {resource.pending ? <Spinner /> : <RefreshCw />}
      {label}
    </button>
  );
}

type ResultProps<T> = { resource: Resource<T>; children: (data: T & CacheInfo) => ReactNode };

export function ResourceView<T>({
  resource,
  children,
  mobileFallback,
  loadingText,
}: ResultProps<T> & { mobileFallback?: string; loadingText?: string }) {
  const { pending, data, error, retry } = resource;
  const reauth = useContext(SchoolReauth);
  if (mobileFallback && resource.errorStatus === 428)
    return (
      <div role="alert" className="school-reauth">
        <p>{error || "学校统一认证已过期，请重新登录南财课表。"}</p>
        {reauth && <p className="form-hint">重新登录会退出当前网页会话，可用今日校园扫码登录。</p>}
        <div className="button-row">
          {reauth && (
            <button className="button primary" onClick={reauth}>
              重新登录
            </button>
          )}
          <button className="button secondary" disabled={pending} onClick={retry}>
            重试
          </button>
        </div>
        <p className="form-hint">{mobileFallback}</p>
      </div>
    );
  if (!data) {
    if (pending)
      return (
        <div className="academic-loading">
          <Spinner label={loadingText} />
          {loadingText ?? "正在读取教务数据…"}
        </div>
      );
    return (
      <div role="alert">
        <EmptyState
          icon={<AlertCircle />}
          title="暂时无法读取数据"
          text={error || "请稍后重试"}
          action={
            <button className="button secondary" onClick={retry}>
              <RefreshCw />
              重试
            </button>
          }
        />
        {mobileFallback && <p className="form-hint">{mobileFallback}</p>}
      </div>
    );
  }
  return (
    <>
      {(error || data.stale) && (
        <p className="academic-warning" role="alert">
          <AlertCircle />
          {error || "教务系统暂时无法连接"}，正在显示
          {data.fetched_at ? ` ${formatDateTime(data.fetched_at)} ` : "上次"}的数据。
        </p>
      )}
      {children(data)}
    </>
  );
}

export function AcademicPanel<T>({
  title,
  description,
  actions,
  toolbar,
  resource,
  children,
}: ResultProps<T> & {
  title: string;
  description?: string;
  actions?: ReactNode;
  toolbar?: ReactNode;
}) {
  return (
    <section className="academic-panel" aria-label={title}>
      <header className="academic-panel-head">
        <div>
          <h2>{title}</h2>
          {description && <p>{description}</p>}
        </div>
        <div className="button-row">
          {actions}
          <Refresh resource={resource} />
        </div>
      </header>
      {toolbar}
      <ResourceView resource={resource}>{children}</ResourceView>
    </section>
  );
}

export function SemesterSelect({
  me,
  value,
  onChange,
}: {
  me: Me;
  value: number;
  onChange: (value: number) => void;
}) {
  return (
    <select
      className="select"
      value={value}
      onChange={(e) => onChange(Number(e.target.value))}
      aria-label="选择学期"
    >
      {me.semesters.map((item) => (
        <option key={item.id} value={item.id}>
          {item.name}
          {item.id === me.current_semester_id ? " · 当前" : ""}
        </option>
      ))}
    </select>
  );
}

export function Metric({ label, value, suffix }: { label: string; value?: number | null; suffix?: string }) {
  return (
    <article className="metric-card">
      <span>{label}</span>
      <strong>
        {value ?? "—"}
        {suffix && <small>{suffix}</small>}
      </strong>
    </article>
  );
}
