import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { ExternalLink, Github, PenLine, Sparkles, X } from "lucide-react";
import { useTheme } from "../theme";

export const cx = (...names: Array<string | false | null | undefined>) => names.filter(Boolean).join(" ");
export const cssVars = (values: Record<string, string | number>) => values as CSSProperties;
export const REPO_URL = "https://github.com/LokmenoWer/nufe-kebiao";

export function OpenSourceCard({ className = "" }: { className?: string }) {
  return <a className={cx("open-source-card", className)} href={REPO_URL} target="_blank" rel="noreferrer" aria-label="在 GitHub 查看南财课表开源项目">
    <Github /><span><strong>项目开源地址</strong><small>github.com/LokmenoWer/<wbr />nufe-kebiao</small></span><ExternalLink />
  </a>;
}

export function useMediaQuery(query: string) {
  const [matches, setMatches] = useState(() => matchMedia(query).matches);
  useEffect(() => {
    const media = matchMedia(query);
    const update = () => setMatches(media.matches);
    update();
    media.addEventListener("change", update);
    return () => media.removeEventListener("change", update);
  }, [query]);
  return matches;
}

export function Logo({ compact = false }: { compact?: boolean }) {
  return <span className={cx("logo", compact && "compact")} aria-label="南财课表">
    <span className="logo-mark" aria-hidden="true"><i /><i /><i /><i /></span>
    {!compact && <span className="logo-type"><strong>南财课表</strong><small>NUFE · TIMETABLE</small></span>}
  </span>;
}

export function StyleSwitcher() {
  const { uiStyle, setUiStyle } = useTheme();
  const sketch = uiStyle === "sketch";
  return <button className={cx("style-switch", sketch && "active")} onClick={() => setUiStyle(sketch ? "modern" : "sketch")} aria-pressed={sketch} aria-label={sketch ? "切换到简洁风格" : "切换到手帐风格"} title={sketch ? "切换到简洁风格" : "切换到手帐风格"}>
    {sketch ? <Sparkles /> : <PenLine />}<span>{sketch ? "简洁" : "手帐"}</span>
  </button>;
}

export function Modal({ title, children, onClose, className, wide = false }: { title: string; children: ReactNode; onClose: () => void; className?: string; wide?: boolean }) {
  const panel = useRef<HTMLElement>(null);
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    panel.current?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
      if (event.key !== "Tab" || !panel.current) return;
      const nodes = Array.from(panel.current.querySelectorAll<HTMLElement>('button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex="0"]'));
      if (!nodes.length) return;
      const first = nodes[0];
      const last = nodes[nodes.length - 1];
      if (event.shiftKey && (document.activeElement === first || document.activeElement === panel.current)) { event.preventDefault(); last.focus(); }
      else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
    };
    document.addEventListener("keydown", onKey);
    return () => {
      document.body.style.overflow = overflow;
      document.removeEventListener("keydown", onKey);
      previous?.focus();
    };
  }, [onClose]);
  return createPortal(<div className="modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget) onClose(); }}>
    <section ref={panel} tabIndex={-1} className={cx("modal-card", wide && "wide", className)} role="dialog" aria-modal="true" aria-label={title}>
      <div className="modal-grabber" aria-hidden="true" />
      <button className="icon-button modal-close" aria-label="关闭" onClick={onClose}><X /></button>
      {children}
    </section>
  </div>, document.body);
}

export function Spinner({ label = "加载中" }: { label?: string }) {
  return <span className="spinner" role="status" aria-label={label} />;
}

export function EmptyState({ icon, title, text, action }: { icon: ReactNode; title: string; text: string; action?: ReactNode }) {
  return <div className="empty-state"><div className="empty-doodle">{icon}</div><h3>{title}</h3><p>{text}</p>{action}</div>;
}

export function Toggle({ checked, onChange, label, description, disabled = false }: { checked: boolean; onChange: (value: boolean) => void; label: string; description?: string; disabled?: boolean }) {
  return <label className={cx("toggle-row", disabled && "disabled")}><span><strong>{label}</strong>{description && <small>{description}</small>}</span><input type="checkbox" checked={checked} onChange={(event) => onChange(event.target.checked)} disabled={disabled} /><i className="toggle-track" aria-hidden="true"><b /></i></label>;
}

export function PageHeading({ eyebrow, title, description, actions }: { eyebrow: string; title: string; description?: string; actions?: ReactNode }) {
  return <header className="page-heading"><div><span className="eyebrow">{eyebrow}</span><h1>{title}</h1>{description && <p>{description}</p>}</div>{actions && <div className="page-actions">{actions}</div>}</header>;
}
