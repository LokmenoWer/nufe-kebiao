import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { Copy, Link2, type LucideIcon } from "lucide-react";
import { api, errorMessage } from "../api";
import { useFeedback } from "./Feedback";
import type { Me } from "../types";

export interface PanelProps {
  me: Me;
  onMeChange: (patch: Partial<Me>) => void;
}

export type DeviceLinks = Required<Pick<Me, "widget_url" | "mobile_url">>;

export function PanelHeading({
  icon: Icon,
  title,
  subtitle,
  status,
  tone = "",
}: {
  icon: LucideIcon;
  title: string;
  subtitle: string;
  status?: string;
  tone?: "info" | "ok" | "";
}) {
  return (
    <div className="connection-panel-head">
      <span className="connection-icon">
        <Icon />
      </span>
      <div>
        <h2>{title}</h2>
        <p>{subtitle}</p>
      </div>
      {status && (
        <span className={`status-pill ${tone}`}>
          <i />
          {status}
        </span>
      )}
    </div>
  );
}

// Serialize operations that change the same settings. A double submit must not rotate a link twice.
export function usePanelAction() {
  const current = useRef(false);
  const [action, setAction] = useState("");
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const clear = () => {
    setError("");
    setNotice("");
  };
  async function run(name: string, perform: () => Promise<void>) {
    if (current.current) return;
    current.current = true;
    clear();
    setAction(name);
    try {
      await perform();
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setAction("");
      current.current = false;
    }
  }
  const message = error ? (
    <p className="form-error-block" role="alert">
      {error}
    </p>
  ) : notice ? (
    <p className="form-notice" role="status">
      {notice}
    </p>
  ) : null;
  return { run, action, busy: Boolean(action), message, clear, setNotice, setError };
}

// A write can invalidate a pending read. Aborting the read also prevents a stale error replacing a success.
export function usePanelData<T>(path: string | null, key?: string | null) {
  const [data, setData] = useState<T | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const request = useRef<AbortController | null>(null);
  const mounted = useRef(false);
  const cancel = useCallback(() => {
    request.current?.abort();
    request.current = null;
    setLoading(false);
    setError("");
  }, []);
  const load = useCallback(async () => {
    if (!mounted.current || !path || request.current) return;
    const controller = new AbortController();
    request.current = controller;
    setLoading(true);
    try {
      const result = await api.get<T>(path, { signal: controller.signal });
      if (!controller.signal.aborted) {
        setData(result);
        setError("");
      }
    } catch (err) {
      if (!controller.signal.aborted) setError(errorMessage(err));
    } finally {
      if (request.current === controller) {
        request.current = null;
        setLoading(false);
      }
    }
  }, [path]);
  useEffect(() => {
    mounted.current = true;
    setData(null);
    setError("");
    setLoading(false);
    void load();
    return () => {
      mounted.current = false;
      request.current?.abort();
      request.current = null;
    };
  }, [load, key]);
  const retry = error && (
    <div className="button-row">
      <p role="alert" className="form-error-block">
        {error}
      </p>
      <button className="button secondary small" disabled={loading} onClick={load}>
        重新加载
      </button>
    </div>
  );
  return { data, setData, loading, load, retry, cancel };
}

export function SecretLink({
  label,
  value,
  disabled,
  children,
}: {
  label: string;
  value: string;
  disabled?: boolean;
  children?: ReactNode;
}) {
  const { toast } = useFeedback();
  const field = useRef<HTMLInputElement>(null);
  async function copy() {
    try {
      await navigator.clipboard.writeText(value);
      toast(`${label}已复制`, "success");
    } catch {
      field.current?.focus();
      field.current?.select();
      toast("浏览器未允许自动复制，请手动复制选中的链接", "info");
    }
  }
  return (
    <div className={children ? "pair-link" : "secret-link"}>
      {!children && <Link2 />}
      <input
        ref={field}
        value={value}
        readOnly
        placeholder="尚未生成订阅链接"
        aria-label={label}
        onFocus={(e) => e.currentTarget.select()}
      />
      {children}
      <button
        type="button"
        className="button secondary"
        aria-label={`复制${label}`}
        disabled={!value || disabled}
        onClick={copy}
      >
        <Copy />
        {!children && "复制"}
      </button>
    </div>
  );
}
