import { useMemo, useState } from "react";
import { Link, useSearchParams } from "react-router";
import { FileUp, MountainSnow, Plus, Route as RouteIcon, Sparkles } from "lucide-react";
import { api } from "../api/api";
import type { Activity, Ascent, Library, PeakRef, PlannedRoute } from "../api/types";
import { ActivityRow } from "../design/ActivityRow";
import { EmptyState, ErrorBox, Loading, PageHead, SectionHeader, Segmented, stagger } from "../design/components";
import { fmtDateShort, fmtDuration, fmtInt, fmtKm, fmtMeters, plural } from "../lib/format";
import { mide } from "../kit/routeEstimate";
import { sportTitle } from "../kit/sport";
import { useAsync } from "../lib/useAsync";
import { TerrainMap } from "../map/TerrainMap";
import { mapboxgl } from "../map/mapbox";
import { peakMarkerElement } from "../map/RouteMap";

export interface PeakEntry {
  peak: PeakRef;
  ascents: Ascent[];
  first: number;
  last: number;
}

/** Ascensiones agrupadas por pico. */
export function peakEntries(ascents: Ascent[]): PeakEntry[] {
  const map = new Map<number, PeakEntry>();
  for (const a of ascents) {
    const e = map.get(a.peak.id);
    if (e) {
      e.ascents.push(a);
      e.first = Math.min(e.first, a.summitedAt);
      e.last = Math.max(e.last, a.summitedAt);
    } else map.set(a.peak.id, { peak: a.peak, ascents: [a], first: a.summitedAt, last: a.summitedAt });
  }
  return [...map.values()];
}

type Grouping = "range" | "altitude" | "year";

function band(ele: number | null): string {
  if (ele == null) return "Sin altitud";
  if (ele >= 4000) return "Cuatromiles";
  if (ele >= 3000) return "Tresmiles";
  if (ele >= 2000) return "Dosmiles";
  return "Menos de 2.000 m";
}
const BAND_ORDER = ["Cuatromiles", "Tresmiles", "Dosmiles", "Menos de 2.000 m", "Sin altitud"];

function shelves(entries: PeakEntry[], grouping: Grouping): { title: string; peaks: PeakEntry[] }[] {
  const groups = new Map<string, PeakEntry[]>();
  for (const e of entries) {
    const key = grouping === "range" ? (e.peak.range ?? "Otras zonas") : grouping === "altitude" ? band(e.peak.ele) : String(new Date(e.last).getFullYear());
    groups.set(key, [...(groups.get(key) ?? []), e]);
  }
  const out = [...groups.entries()].map(([title, peaks]) => ({ title, peaks: peaks.sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0)) }));
  if (grouping === "altitude") return out.sort((a, b) => BAND_ORDER.indexOf(a.title) - BAND_ORDER.indexOf(b.title));
  if (grouping === "year") return out.sort((a, b) => Number(b.title) - Number(a.title));
  // Por cordillera: la de más picos primero, «Otras zonas» al final
  return out.sort((a, b) => (a.title === "Otras zonas" ? 1 : b.title === "Otras zonas" ? -1 : b.peaks.length - a.peaks.length));
}

type Tab = "peaks" | "activities" | "planned";
const TAB_PARAM: Record<Tab, string> = { peaks: "picos", activities: "actividades", planned: "por-hacer" };

export function Summits() {
  const library = useAsync(() => api.library(), []);
  const stats = useAsync(() => api.stats(null), []);
  const [params, setParams] = useSearchParams();
  const tab = ((Object.keys(TAB_PARAM) as Tab[]).find((t) => TAB_PARAM[t] === params.get("ver")) ?? "peaks") as Tab;
  const setTab = (t: Tab) => setParams(t === "peaks" ? {} : { ver: TAB_PARAM[t] }, { replace: true });

  if (library.loading && !library.data) return <Loading />;
  if (library.error) return <div className="page"><ErrorBox error={library.error} retry={library.reload} /></div>;
  const data = library.data!;
  const tabs = (
    <Segmented
      value={tab}
      onChange={setTab}
      options={[
        { value: "peaks", label: "Tus picos" },
        { value: "activities", label: "Actividades" },
        { value: "planned", label: "Por hacer" },
      ]}
    />
  );

  if (tab === "planned") {
    return (
      <div className="page">
        <PageHead title="Cumbres" actions={tabs} />
        <PlannedList climbed={new Set(data.ascents.map((a) => a.peak.id))} />
      </div>
    );
  }

  if (data.ascents.length === 0) {
    return (
      <div className="page">
        <PageHead title="Cumbres" actions={tabs} />
        <EmptyState
          icon={MountainSnow}
          title="Tu biblioteca de cumbres"
          message="Trae tu historial de Strava o sube archivos GPX, FIT o TCX. Lo que subas desde el iPhone también aparece aquí."
          action={
            <Link to="/anadir" className="btn primary">
              <Plus /> Añadir rutas
            </Link>
          }
        />
      </div>
    );
  }

  return (
    <div className="page">
      <PageHead title="Cumbres" actions={tabs} />
      {data.summary.highestPeak && <SummitHero library={data} gain={stats.data?.totals.gain ?? null} />}
      {tab === "peaks" ? <PeakShelves ascents={data.ascents} /> : <ActivityList />}
    </div>
  );
}

/** Tu cima más alta en relieve 3D, girando despacio, con las cifras encima (como en la app). */
function SummitHero({ library, gain }: { library: Library; gain: number | null }) {
  const peak = library.summary.highestPeak!;
  return (
    <Link to={`/pico/${peak.id}`} className="hero appear">
      <TerrainMap
        className="rounded"
        style={{ height: 420 }}
        interactive={false}
        center={[peak.lon, peak.lat]}
        zoom={13.2}
        pitch={66}
        bearing={-30}
        look={{ places: false, exaggeration: 1.4 }}
        onReady={(map) => {
          new mapboxgl.Marker({ element: peakMarkerElement(peak), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
          let bearing = map.getBearing();
          const spin = () => {
            if (!map.getContainer().isConnected) return;
            bearing += 0.035;
            map.setBearing(bearing);
            requestAnimationFrame(spin);
          };
          requestAnimationFrame(spin);
        }}
      >
        <div className="hero-shade" />
        <div className="hero-text">
          <div className="eyebrow">Tu cima más alta</div>
          <div className="hero-title">
            {peak.nameEs ?? peak.name}
            {peak.ele != null && <span className="num"> {fmtMeters(peak.ele)} m</span>}
          </div>
          <div className="hero-stats num">
            <div>
              <b>{fmtInt(library.summary.uniquePeaks)}</b>
              <span>Picos</span>
            </div>
            <div>
              <b>{fmtInt(library.summary.ascents)}</b>
              <span>Ascensiones</span>
            </div>
            {gain != null && (
              <div>
                <b>
                  {fmtInt(gain)}
                  <small> m</small>
                </b>
                <span>Desnivel</span>
              </div>
            )}
          </div>
        </div>
      </TerrainMap>
    </Link>
  );
}

function PeakShelves({ ascents }: { ascents: Ascent[] }) {
  const [grouping, setGrouping] = useState<Grouping>("range");
  const groups = useMemo(() => shelves(peakEntries(ascents), grouping), [ascents, grouping]);
  return (
    <section>
      <div className="shelf-bar">
        <Segmented
          value={grouping}
          onChange={setGrouping}
          options={[
            { value: "range", label: "Cordillera" },
            { value: "altitude", label: "Altitud" },
            { value: "year", label: "Año" },
          ]}
        />
      </div>
      {groups.map((g) => (
        <div key={g.title}>
          <SectionHeader title={g.title} trailing={<span className="muted">{plural(g.peaks.length, "pico", "picos")}</span>} />
          <div className="grid auto">
            {g.peaks.map((e, i) => (
              <Link key={e.peak.id} to={`/pico/${e.peak.id}`} className="peak-card pressable appear" style={stagger(i)}>
                <div className="peak-card-top">
                  <MountainSnow size={18} strokeWidth={1.4} className="accent" />
                  {e.ascents.length > 1 && <span className="chip accent num">×{e.ascents.length}</span>}
                </div>
                <div className="peak-name">{e.peak.nameEs ?? e.peak.name}</div>
                <div className="peak-ele num">{e.peak.ele != null ? `${fmtMeters(e.peak.ele)} m` : "—"}</div>
                <div className="muted" style={{ fontSize: 12 }}>
                  {e.ascents.length > 1 ? `Última: ${fmtDateShort(e.last)}` : fmtDateShort(e.last)}
                </div>
              </Link>
            ))}
          </div>
        </div>
      ))}
    </section>
  );
}

/** Todas las salidas, de la más reciente a la más antigua, con o sin cima. */
export function ActivityList({ onlySummits = false }: { onlySummits?: boolean }) {
  const [pages, setPages] = useState<Activity[][]>([]);
  const [next, setNext] = useState<number | null | undefined>(undefined);
  const [filter, setFilter] = useState<"summits" | "all">(onlySummits ? "summits" : "all");
  const first = useAsync(async () => {
    const page = await api.activities(undefined, 50);
    setPages([page.activities]);
    setNext(page.nextBefore);
    return page;
  }, []);
  const [loadingMore, setLoadingMore] = useState(false);
  const all = pages.flat();
  const shown = filter === "summits" ? all.filter((a) => (a.ascents ?? []).length > 0) : all;

  if (first.loading && !pages.length) return <Loading />;
  if (first.error) return <ErrorBox error={first.error} retry={first.reload} />;
  return (
    <section>
      <div className="shelf-bar">
        <Segmented
          value={filter}
          onChange={setFilter}
          options={[
            { value: "all", label: "Todas" },
            { value: "summits", label: "Con cima" },
          ]}
        />
      </div>
      <div className="list">
        {shown.map((a, i) => (
          <ActivityRow key={a.id} activity={a} index={i % 20} />
        ))}
      </div>
      {next != null && (
        <div className="center" style={{ padding: "24px 0" }}>
          <button
            className="btn secondary"
            disabled={loadingMore}
            onClick={async () => {
              setLoadingMore(true);
              try {
                const page = await api.activities(next, 50);
                setPages((p) => [...p, page.activities]);
                setNext(page.nextBefore);
              } finally {
                setLoadingMore(false);
              }
            }}
          >
            {loadingMore ? "Cargando…" : "Cargar más"}
          </button>
        </div>
      )}
    </section>
  );
}

/** Las rutas por hacer (como `PlannedRoutesSection`): las cimas nuevas para ti, en acento. */
function PlannedList({ climbed }: { climbed: Set<number> }) {
  const routes = useAsync(() => api.plannedRoutes(), []);
  if (routes.loading && !routes.data) return <Loading />;
  if (routes.error) return <ErrorBox error={routes.error} retry={routes.reload} />;
  const list = routes.data!;
  const actions = (
    <>
      <Link to="/disenar" className="btn primary small">
        <RouteIcon size={15} /> Diseñar una ruta
      </Link>
      <Link to="/anadir" className="btn secondary small">
        <FileUp size={15} /> Traer un GPX
      </Link>
    </>
  );
  if (!list.length) {
    return (
      <EmptyState
        icon={RouteIcon}
        title="Rutas por hacer"
        message="Diseña una ruta por los senderos o trae el GPX de una que quieras hacer. Aquí verás su tiempo, sus cimas y el vuelo en 3D."
        action={<div className="row-actions">{actions}</div>}
      />
    );
  }
  return (
    <section>
      <SectionHeader title="Por hacer" trailing={<div className="row-actions">{actions}</div>} />
      <div className="grid auto wide">
        {list.map((r, i) => (
          <PlannedCard key={r.id} route={r} climbed={climbed} index={i} />
        ))}
      </div>
    </section>
  );
}

function PlannedCard({ route, climbed, index }: { route: PlannedRoute; climbed: Set<number>; index: number }) {
  const duration = mide(route.distanceM ?? 0, route.elevGainM ?? 0, route.elevLossM ?? route.elevGainM ?? 0);
  return (
    <Link to={`/ruta/${route.id}`} className="card boxed planned-card pressable appear" style={stagger(index)}>
      <div className="planned-card-head">
        <div className="title">{route.title ?? "Ruta por hacer"}</div>
        {route.origin === "designed" && <span className="chip accent">Diseñada</span>}
      </div>
      <div className="meta muted">
        {sportTitle(route.sportType)} · unas {fmtDuration(duration)}
      </div>
      <div className="planned-figures num">
        <div>
          <b>{fmtKm(route.distanceM ?? 0)}</b>
          <span>km</span>
        </div>
        <div>
          <b>{fmtInt(route.elevGainM ?? 0)}</b>
          <span>m+</span>
        </div>
        <div>
          <b>{route.peaks.length}</b>
          <span>{route.peaks.length === 1 ? "cima" : "cimas"}</span>
        </div>
      </div>
      {route.peaks.length > 0 && (
        <div className="peak-chips">
          {route.peaks.map((p) => {
            const isNew = !climbed.has(p.id);
            return (
              <span key={p.id} className={`chip${isNew ? " solid" : ""}`}>
                {isNew && <Sparkles size={11} />} {p.nameEs ?? p.name}
              </span>
            );
          })}
        </div>
      )}
    </Link>
  );
}
