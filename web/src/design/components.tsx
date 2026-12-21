import { useEffect, useState, type CSSProperties, type ReactNode } from "react";
import { Link } from "react-router";
import type { LucideIcon } from "lucide-react";
import { avatarURL } from "../api/api";

/** Encabezado en versalitas con filo fino (como `SectionHeader`). */
export function SectionHeader({ title, trailing }: { title: string; trailing?: ReactNode }) {
  return (
    <div className="section-header">
      <div className="row">
        <h2>{title}</h2>
        {trailing && <span className="trailing">{trailing}</span>}
      </div>
    </div>
  );
}

export function PageHead({ title, sub, actions }: { title: ReactNode; sub?: ReactNode; actions?: ReactNode }) {
  return (
    <header className="page-head">
      <div>
        <h1>{title}</h1>
        {sub && <p className="sub">{sub}</p>}
      </div>
      {actions && <div className="actions">{actions}</div>}
    </header>
  );
}

export interface StatItem {
  label: string;
  value: string;
  unit?: string;
}

/** Cifras en fila separadas por un filo (como `StatRow`). */
export function StatRow({ stats }: { stats: StatItem[] }) {
  return (
    <div className="stat-row">
      {stats.map((s) => (
        <div className="stat" key={s.label}>
          <div className="label">{s.label}</div>
          <div>
            <span className="value">{s.value}</span>
            {s.unit && <span className="unit">{s.unit}</span>}
          </div>
        </div>
      ))}
    </div>
  );
}

export function EmptyState({
  icon: Icon,
  title,
  message,
  action,
}: {
  icon: LucideIcon;
  title: string;
  message: string;
  action?: ReactNode;
}) {
  return (
    <div className="empty appear">
      <Icon className="icon" strokeWidth={1.2} />
      <div>
        <h3>{title}</h3>
        <p style={{ marginTop: 4 }}>{message}</p>
      </div>
      {action}
    </div>
  );
}

export const Spinner = () => <div className="spinner" role="status" aria-label="Cargando" />;

export function Loading() {
  return (
    <div className="center">
      <Spinner />
    </div>
  );
}

export function ErrorBox({ error, retry }: { error: Error; retry?: () => void }) {
  return (
    <div className="error-box" role="alert">
      {error.message}{" "}
      {retry && (
        <button className="btn ghost small" onClick={retry}>
          Reintentar
        </button>
      )}
    </div>
  );
}

export function Avatar({
  user,
  size = 36,
}: {
  user: { id: string; displayName: string; avatarKey?: string | null } | null | undefined;
  size?: number;
}) {
  const initial = user?.displayName?.trim()?.[0]?.toUpperCase() ?? "·";
  return (
    <div className="avatar" style={{ width: size, height: size, fontSize: size * 0.4 }}>
      {user?.avatarKey ? <img src={avatarURL(user.id, user.avatarKey)} alt="" loading="lazy" /> : initial}
    </div>
  );
}

export function UserLink({ user, children }: { user: { username: string }; children: ReactNode }) {
  return <Link to={`/u/${encodeURIComponent(user.username)}`}>{children}</Link>;
}

/** Retraso escalonado para `.appear` (como `staggeredAppear`). */
export const stagger = (i: number): CSSProperties => ({ ["--i" as string]: Math.min(i, 14) });

export function Dialog({ title, children, onClose }: { title: string; children: ReactNode; onClose: () => void }) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);
  return (
    <div className="dialog-backdrop" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="dialog" role="dialog" aria-modal="true" aria-label={title}>
        <h2>{title}</h2>
        {children}
      </div>
    </div>
  );
}

/** Aviso breve abajo. */
export function useToast(): [ReactNode, (text: string) => void] {
  const [text, setText] = useState<string | null>(null);
  useEffect(() => {
    if (!text) return;
    const t = setTimeout(() => setText(null), 2600);
    return () => clearTimeout(t);
  }, [text]);
  return [text ? <div className="toast">{text}</div> : null, setText];
}

export function Segmented<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: { value: T; label: string }[];
  onChange: (v: T) => void;
}) {
  return (
    <div className="segmented" role="tablist">
      {options.map((o) => (
        <button key={o.value} role="tab" aria-selected={o.value === value} className={o.value === value ? "on" : ""} onClick={() => onChange(o.value)}>
          {o.label}
        </button>
      ))}
    </div>
  );
}
