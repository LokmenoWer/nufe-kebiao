import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from "react";
import { Dialog } from "./Dialog";
import { AlertTriangle, Check, Info, X } from "lucide-react";

export type ToastTone = "success" | "error" | "info";
interface ToastItem {
  id: number;
  message: string;
  tone: ToastTone;
}
interface ConfirmOptions {
  title: string;
  message: string;
  confirmText?: string;
  danger?: boolean;
}
interface FeedbackValue {
  toast: (message: string, tone?: ToastTone) => void;
  confirm: (options: ConfirmOptions) => Promise<boolean>;
}

const FeedbackContext = createContext<FeedbackValue | null>(null);

export function FeedbackProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<ToastItem[]>([]);
  const [confirmState, setConfirmState] = useState<ConfirmOptions | null>(null);
  const nextId = useRef(0);
  const timers = useRef(new Map<number, number>());
  const pending = useRef<((value: boolean) => void) | null>(null);
  const dismiss = useCallback((id: number) => {
    window.clearTimeout(timers.current.get(id));
    timers.current.delete(id);
    setToasts((items) => items.filter((item) => item.id !== id));
  }, []);
  const toast = useCallback(
    (message: string, tone: ToastTone = "info") => {
      const id = ++nextId.current;
      setToasts((items) => [...items, { id, message, tone }]);
      timers.current.set(
        id,
        window.setTimeout(() => dismiss(id), tone === "error" ? 6000 : 3600),
      );
    },
    [dismiss],
  );
  const confirm = useCallback(
    (options: ConfirmOptions) =>
      new Promise<boolean>((resolve) => {
        if (pending.current) {
          resolve(false);
          return;
        }
        pending.current = resolve;
        setConfirmState(options);
      }),
    [],
  );
  function closeConfirm(result: boolean) {
    pending.current?.(result);
    pending.current = null;
    setConfirmState(null);
  }
  useEffect(() => {
    const current = timers.current;
    return () => {
      current.forEach((timer) => window.clearTimeout(timer));
      current.clear();
      pending.current?.(false);
      pending.current = null;
    };
  }, []);

  return (
    <FeedbackContext.Provider value={{ toast, confirm }}>
      {children}
      <div className="toast-region" aria-live="polite" aria-atomic="false">
        {toasts.map((item) => (
          <div className={`toast toast-${item.tone}`} key={item.id}>
            <span className="toast-icon">
              {item.tone === "success" ? <Check /> : item.tone === "error" ? <AlertTriangle /> : <Info />}
            </span>
            <span>{item.message}</span>
            <button aria-label="关闭提示" onClick={() => dismiss(item.id)}>
              <X />
            </button>
          </div>
        ))}
      </div>
      {confirmState && (
        <Dialog title={confirmState.title} className="confirm-card" alert onClose={() => closeConfirm(false)}>
          <div className={`confirm-symbol ${confirmState.danger ? "danger" : ""}`}>
            <AlertTriangle />
          </div>
          <h2 id="confirm-title">{confirmState.title}</h2>
          <p id="confirm-message">{confirmState.message}</p>
          <div className="button-row end">
            <button className="button secondary" onClick={() => closeConfirm(false)}>
              再想想
            </button>
            <button
              className={`button ${confirmState.danger ? "danger" : "primary"}`}
              onClick={() => closeConfirm(true)}
            >
              {confirmState.confirmText || "确认"}
            </button>
          </div>
        </Dialog>
      )}
    </FeedbackContext.Provider>
  );
}

export function useFeedback() {
  const value = useContext(FeedbackContext);
  if (!value) throw new Error("useFeedback must be used within FeedbackProvider");
  return value;
}
