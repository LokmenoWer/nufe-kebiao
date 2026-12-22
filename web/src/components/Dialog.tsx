import { useLayoutEffect, useRef, type ReactNode } from "react";
import { createPortal } from "react-dom";

interface DialogProps {
  title: string;
  className: string;
  children: ReactNode;
  onClose: () => void;
  alert?: boolean;
}

/** Native modal dialogs isolate focus and restore it to the opener, including stacked confirmations. */
export function Dialog({ title, className, children, onClose, alert = false }: DialogProps) {
  const ref = useRef<HTMLDialogElement>(null);
  useLayoutEffect(() => {
    const dialog = ref.current!;
    const previous = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    dialog.showModal();
    return () => {
      dialog.close();
      document.body.style.overflow = previous;
    };
  }, []);
  return createPortal(
    <dialog
      ref={ref}
      className="modal-backdrop"
      aria-label={title}
      aria-modal="true"
      role={alert ? "alertdialog" : "dialog"}
      aria-describedby={alert ? "confirm-message" : undefined}
      onCancel={(event) => {
        event.preventDefault();
        onClose();
      }}
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <section className={className}>{children}</section>
    </dialog>,
    document.body,
  );
}
