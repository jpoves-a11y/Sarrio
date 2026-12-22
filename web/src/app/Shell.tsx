import { useEffect, useState } from "react";
import { Suspense } from "react";
import { Link, NavLink, Outlet, useLocation, useNavigate } from "react-router";
import { Bell, Globe, Medal, MountainSnow, Plus, Settings, Users } from "lucide-react";
import { api } from "../api/api";
import { useSession } from "../auth/session";
import { Avatar, Loading } from "../design/components";
import type { BadgeCounts } from "../api/types";
import { useImport } from "../import/importStore";
import { isSearchShortcut } from "./PeakSearch";

const COUNTS_EVENT = "sarrio:counts";
/** Que la barra lateral vuelva a pedir las novedades (al leer los avisos o abrir Amigos). */
export const refreshCounts = () => window.dispatchEvent(new Event(COUNTS_EVENT));

/** Barra lateral con las mismas pestañas que la app: Cumbres, Amigos, Globo, Logros y Perfil. */
export function Shell() {
  const { me } = useSession();
  const location = useLocation();
  const navigate = useNavigate();
  const [counts, setCounts] = useState<BadgeCounts | null>(null);

  // ⌘K / Ctrl+K: buscar un pico, en el Globo (como en la app)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!isSearchShortcut(e)) return;
      e.preventDefault();
      // El diseñador tiene su propio buscador: allí, el atajo lo enfoca (`Designer.tsx`)
      if (window.location.pathname.startsWith("/disenar")) return;
      navigate("/globo", { state: { search: Date.now() } });
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [navigate]);

  // Al entrar, cuando el navegador está libre: las zonas de tus picos, precargadas en segundo plano
  // (el módulo de mapas se carga aparte, solo para esto)
  useEffect(() => {
    if (!me) return;
    let alive = true;
    const t = setTimeout(() => {
      void import("../map/prefetch").then(({ whenIdle, prefetchPeakZones }) =>
        whenIdle(() => {
          if (alive) void api.library().then((l) => alive && prefetchPeakZones(l.ascents), () => undefined);
        }),
      );
    }, 6000);
    return () => {
      alive = false;
      clearTimeout(t);
    };
  }, [me?.id]); // eslint-disable-line react-hooks/exhaustive-deps

  // Novedades de amigos y notificaciones, al cambiar de página y cada minuto
  useEffect(() => {
    let alive = true;
    const load = () => api.badgeCounts().then((c) => alive && setCounts(c), () => undefined);
    load();
    const t = setInterval(load, 60_000);
    window.addEventListener(COUNTS_EVENT, load);
    return () => {
      alive = false;
      clearInterval(t);
      window.removeEventListener(COUNTS_EVENT, load);
    };
  }, [location.pathname]);

  const nav = [
    { to: "/cumbres", label: "Cumbres", icon: MountainSnow },
    { to: "/amigos", label: "Amigos", icon: Users, count: counts?.feed },
    { to: "/globo", label: "Globo", icon: Globe },
    { to: "/logros", label: "Logros", icon: Medal },
    { to: "/notificaciones", label: "Avisos", icon: Bell, count: counts?.notifications },
  ];

  return (
    <div className="shell">
      <aside className="sidebar">
        <Link to="/cumbres" className="brand" aria-label="Sarrio">
          <img className="mark" src="/brand/sarrio-mark.svg" alt="" />
          <img className="word" src="/brand/wordmark.png" alt="Sarrio" />
        </Link>
        <nav className="nav">
          {nav.map(({ to, label, icon: Icon, count }) => (
            <NavLink key={to} to={to} className={({ isActive }) => (isActive ? "active" : "")}>
              <Icon strokeWidth={1.6} />
              <span className="label">{label}</span>
              {!!count && <span className="count num">{count > 99 ? "99+" : count}</span>}
            </NavLink>
          ))}
        </nav>
        <Link to="/anadir" className="btn primary" style={{ justifyContent: "flex-start" }}>
          <Plus strokeWidth={2} />
          <span className="label">Añadir rutas</span>
        </Link>
        <ImportPill />
        <div className="spacer" />
        <nav className="nav">
          <NavLink to="/ajustes" className={({ isActive }) => (isActive ? "active" : "")}>
            <Settings strokeWidth={1.6} />
            <span className="label">Ajustes</span>
          </NavLink>
        </nav>
        {me && (
          <NavLink to="/perfil" className={({ isActive }) => `me ${isActive ? "active" : ""}`}>
            <Avatar user={me} size={34} />
            <div className="who">
              <b>{me.displayName}</b>
              <span>@{me.username}</span>
            </div>
          </NavLink>
        )}
      </aside>
      <main className="main">
        <Suspense fallback={<Loading />}>
          <Outlet />
        </Suspense>
      </main>
    </div>
  );
}

/** La importación sigue mientras se navega: su progreso, en la barra lateral. */
function ImportPill() {
  const s = useImport();
  const location = useLocation();
  if ((s.phase !== "running" && s.phase !== "reading") || location.pathname === "/anadir") return null;
  return (
    <Link to="/anadir" className="import-pill">
      <span>
        Importando <b className="num">{s.processed}</b> de <span className="num">{s.total || "…"}</span>
      </span>
      <div className="progress">
        <div className="bar" style={{ width: `${s.total ? (s.processed / s.total) * 100 : 3}%` }} />
      </div>
    </Link>
  );
}
