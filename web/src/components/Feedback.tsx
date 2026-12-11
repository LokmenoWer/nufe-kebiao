import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from "react";
import { AlertTriangle, Check, Info, X } from "lucide-react";

export type ToastTone = "success" | "error" | "info";
interface ToastItem { id: number; message: string; tone: ToastTone }
interface ConfirmOptions { title: string; message: string; confirmText?: string; danger?: boolean }
interface FeedbackValue {
  toast: (message: string, tone?: ToastTone) => void;
  confirm: (options: ConfirmOptions) => Promise<boolean>;
}

const FeedbackContext = createContext<FeedbackValue | null>(null);

export function FeedbackProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<ToastItem[]>([]);
  const [confirmState, setConfirmState] = useState<(ConfirmOptions & { resolve: (value: boolean) => void }) | null>(null);
  const nextId = useRef(0);
  const confirmPanel = useRef<HTMLElement>(null);
  const toast = useCallback((message: string, tone: ToastTone = "info") => {
    const id = ++nextId.current;
    setToasts((items) => [...items, { id, message, tone }]);
    window.setTimeout(() => setToasts((items) => items.filter((item) => item.id !== id)), 3600);
  }, []);
  const confirm = useCallback((options: ConfirmOptions) => new Promise<boolean>((resolve) => {
    setConfirmState({ ...options, resolve });
  }), []);
  const closeConfirm = (result: boolean) => {
    confirmState?.resolve(result);
    setConfirmState(null);
  };

  useEffect(() => {
    if (!confirmState) return;
    const previous = document.activeElement as HTMLElement | null;
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") closeConfirm(false);
      if (event.key !== "Tab" || !confirmPanel.current) return;
      const nodes = Array.from(confirmPanel.current.querySelectorAll<HTMLElement>("button:not([disabled])"));
      const first = nodes[0];
      const last = nodes[nodes.length - 1];
      if (!first || !last) return;
      if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last.focus(); }
      else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
    };
    document.addEventListener("keydown", onKey);
    return () => {
      document.body.style.overflow = overflow;
      document.removeEventListener("keydown", onKey);
      previous?.focus();
    };
  }, [confirmState]);

  return <FeedbackContext.Provider value={{ toast, confirm }}>
    {children}
    <div className="toast-region" aria-live="polite" aria-atomic="false">
      {toasts.map((item) => <div className={`toast toast-${item.tone}`} key={item.id}>
        <span className="toast-icon">{item.tone === "success" ? <Check /> : item.tone === "error" ? <AlertTriangle /> : <Info />}</span>
        <span>{item.message}</span>
        <button aria-label="关闭提示" onClick={() => setToasts((items) => items.filter((other) => other.id !== item.id))}><X /></button>
      </div>)}
    </div>
    {confirmState && <div className="modal-backdrop" role="presentation" onMouseDown={(event) => { if (event.target === event.currentTarget) closeConfirm(false); }}>
      <section ref={confirmPanel} className="confirm-card" role="alertdialog" aria-modal="true" aria-labelledby="confirm-title" aria-describedby="confirm-message">
        <div className={`confirm-symbol ${confirmState.danger ? "danger" : ""}`}><AlertTriangle /></div>
        <h2 id="confirm-title">{confirmState.title}</h2>
        <p id="confirm-message">{confirmState.message}</p>
        <div className="button-row end">
          <button className="button secondary" autoFocus onClick={() => closeConfirm(false)}>再想想</button>
          <button className={`button ${confirmState.danger ? "danger" : "primary"}`} onClick={() => closeConfirm(true)}>{confirmState.confirmText || "确认"}</button>
        </div>
      </section>
    </div>}
  </FeedbackContext.Provider>;
}

export function useFeedback() {
  const value = useContext(FeedbackContext);
  if (!value) throw new Error("useFeedback must be used within FeedbackProvider");
  return value;
}
