import { useEffect, useMemo, useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { ArrowLeft, Download, Moon, Pencil, Play, Signpost, Sparkles, Sunrise, Trash2, TriangleAlert, SlidersHorizontal, Smartphone } from "lucide-react";
import { api } from "../api/api";
import type { PeakRef, PlannedRoute, PlannedRouteDetail } from "../api/types";
import { BreakdownBar } from "../design/BreakdownBar";
import { Dialog, ErrorBox, Loading, SectionHeader, stagger, useToast } from "../design/components";
import { ElevationProfile } from "../design/ElevationProfile";
import { pointDistance } from "../kit/geo";
import { downloadText, slug, toGPX } from "../kit/gpxExport";
import { sunrise, sunset } from "../kit/replay/sun";
import { mide, routeEstimate, timeToReach } from "../kit/routeEstimate";
import { SLOPE_COLORS } from "../kit/slope";
import { sportTitle } from "../kit/sport";
import { DIFFICULTIES, NO_DIFFICULTY, PLACE_KINDS, RESTRICTED_COLOR, SURFACES, WAY_KINDS, routeDistance, type PlaceKind, type RouteStats, type Surface, type WayKind } from "../kit/trails/labels";
import type { TrackPoint } from "../kit/types";
import { fmtDuration, fmtInt, fmtKm, fmtMeters, fmtTime } from "../lib/format";
import { defaultDeparture, plannedPoints } from "../lib/planned";
import { useAsync } from "../lib/useAsync";
import { RouteMap } from "../map/RouteMap";
import { cancelPrefetch, prefetchFlight } from "../map/prefetch";

/** `yyyy-mm-ddThh:mm` en hora local, para `<input type="datetime-local">`. */
const toLocalInput = (ms: number) => {
  const d = new Date(ms);
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
};

export function PlannedRoutePage() {
  const { id = "" } = useParams();
  const detail = useAsync(() => api.plannedRoute(id), [id]);
  const library = useAsync(() => api.library(), []);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  const climbed = new Set((library.data?.ascents ?? []).map((a) => a.peak.id));
  return <RouteView detail={detail.data!} climbed={climbed} onChange={(route) => detail.setData({ ...detail.data!, route })} />;
}

function RouteView({ detail, climbed, onChange }: { detail: PlannedRouteDetail; climbed: Set<number>; onChange: (r: PlannedRoute) => void }) {
  const navigate = useNavigate();
  const { route } = detail;
  const points = useMemo(() => plannedPoints(detail), [detail]);
  // A los 3 s mirando la ruta, su vuelo se precarga en segundo plano
  useEffect(() => {
    if (points.length < 2) return;
    const key = `route:${route.id}`;
    const t = setTimeout(() => prefetchFlight(key, points, route.peaks), 3000);
    return () => {
      clearTimeout(t);
      cancelPrefetch(`flight:${key}`);
    };
  }, [route.id, points, route.peaks]);
  const estimate = useMemo(() => routeEstimate(points), [points]);
  const [departure, setDeparture] = useState(defaultDeparture);
  const [hover, setHover] = useState<TrackPoint | null>(null);
  const [renaming, setRenaming] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [toast, showToast] = useToast();

  const title = route.title ?? "Ruta por hacer";
  const distance = route.distanceM ?? estimate.distance;
  const gain = route.elevGainM ?? estimate.elevationGain;
  // Como `PlannedRoute.estimatedDuration` en la app: con las cifras guardadas
  const duration = mide(distance, gain, route.elevLossM ?? estimate.elevationLoss);
  // Las cimas en el orden en que se pasan, con el tiempo MIDE hasta cada una
  const ordered = useMemo(
    () =>
      route.peaks
        .map((peak) => ({ peak, time: timeToReach(peak.lat, peak.lon, points) }))
        .sort((a, b) => (a.time ?? 0) - (b.time ?? 0)),
    [route.peaks, points],
  );
  const newPeaks = route.peaks.filter((p) => !climbed.has(p.id)).length;
  const summitIndices = route.peaks.map((peak) => ({ index: nearestIndex(points, peak), name: peak.nameEs ?? peak.name }));

  const download = () => {
    downloadText(toGPX({ name: title, segments: [points], type: route.sportType, description: "Ruta por hacer · Sarrio" }), `${slug(title)}.gpx`);
    showToast("GPX descargado");
  };

  return (
    <div className="page">
      <button className="btn ghost small back" onClick={() => navigate(-1)}>
        <ArrowLeft size={16} /> Volver
      </button>
      <header className="detail-head appear">
        <div className="eyebrow accent">Por hacer · {sportTitle(route.sportType)}</div>
        <h1>{title}</h1>
        {newPeaks > 0 && (
          <p className="new-peaks">
            <Sparkles size={15} /> {newPeaks === 1 ? "1 cima nueva para ti" : `${newPeaks} cimas nuevas para ti`}
          </p>
        )}
        <div className="detail-figures num">
          <Figure value={fmtKm(distance)} unit="km" />
          <Figure value={fmtMeters(gain)} unit="m+" />
          <Figure value={fmtDuration(duration)} unit="estimado" />
        </div>
        <div className="detail-meta">
          {points.length >= 2 && (
            <Link to={`/ruta/${route.id}/vuelo?salida=${departure}`} className="btn primary small">
              <Play size={15} /> Ver el vuelo
            </Link>
          )}
          {route.origin === "designed" && (
            <Link to={`/disenar/${route.id}`} className="btn secondary small">
              <SlidersHorizontal size={15} /> Editar ruta
            </Link>
          )}
          <button className="btn secondary small" onClick={download} disabled={points.length < 2}>
            <Download size={15} /> Descargar GPX
          </button>
          <button className="btn ghost small" onClick={() => setRenaming(true)}>
            <Pencil size={15} /> Renombrar
          </button>
          <button className="btn danger small" onClick={() => setConfirmDelete(true)}>
            <Trash2 size={15} /> Borrar
          </button>
        </div>
      </header>

      {points.length >= 2 ? (
        <RouteMap segments={[points]} summits={route.peaks} highlight={hover} onSummitClick={(p) => navigate(`/pico/${p.id}`, { state: { peak: p } })} />
      ) : (
        <div className="card boxed muted">Esta ruta no tiene recorrido.</div>
      )}

      <div className="detail-grid">
        <div>
          <DayCard points={points} duration={duration} ordered={ordered} departure={departure} onDeparture={setDeparture} />
          {points.some((p) => p.ele != null) && (
            <>
              <SectionHeader title="Perfil" />
              <ElevationProfile points={points} summits={summitIndices} onHover={(i) => setHover(i == null ? null : (points[i] ?? null))} />
            </>
          )}
          {route.stats && <RouteStatsSection stats={route.stats} />}
        </div>

        <aside>
          <SectionHeader title="Cimas de la ruta" />
          {ordered.length === 0 ? (
            <p className="muted" style={{ fontSize: 14 }}>Esta ruta no pasa por ninguna cima de la base de datos.</p>
          ) : (
            <div className="list">
              {ordered.map(({ peak, time }, i) => (
                <PeakRow key={peak.id} peak={peak} isNew={!climbed.has(peak.id)} at={time != null ? departure + time * 1000 : null} index={i} />
              ))}
            </div>
          )}
          <div className="card boxed phone-hint appear" style={stagger(4)}>
            <Smartphone size={18} strokeWidth={1.5} className="accent" />
            <p>
              Para seguirla con el GPS y descargarla sin conexión, ábrela en el iPhone: <b>Cumbres › Por hacer</b>.
            </p>
          </div>
        </aside>
      </div>

      {renaming && (
        <RenameDialog
          route={route}
          onClose={() => setRenaming(false)}
          onSaved={(r) => {
            onChange(r);
            setRenaming(false);
            showToast("Guardado");
          }}
        />
      )}
      {confirmDelete && (
        <Dialog title="¿Borrar esta ruta?" onClose={() => setConfirmDelete(false)}>
          <p className="muted">Sale de Por hacer en todos tus dispositivos. No se puede deshacer.</p>
          <div className="actions">
            <button className="btn secondary" onClick={() => setConfirmDelete(false)}>
              Cancelar
            </button>
            <button
              className="btn primary"
              style={{ background: "var(--danger)", boxShadow: "none" }}
              onClick={async () => {
                await api.deletePlannedRoute(route.id);
                navigate("/cumbres?ver=por-hacer", { replace: true });
              }}
            >
              Borrar
            </button>
          </div>
        </Dialog>
      )}
      {toast}
    </div>
  );
}

function nearestIndex(points: TrackPoint[], peak: PeakRef): number {
  let best = 0, bestD = Infinity;
  points.forEach((p, i) => {
    const d = pointDistance(p, { lat: peak.lat, lon: peak.lon });
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  });
  return best;
}

const Figure = ({ value, unit }: { value: string; unit: string }) => (
  <div>
    <b>{value}</b>
    <span>{unit}</span>
  </div>
);

function PeakRow({ peak, isNew, at, index }: { peak: PeakRef; isNew: boolean; at: number | null; index: number }) {
  return (
    <Link to={`/pico/${peak.id}`} state={{ peak }} className="row-item link appear" style={stagger(index + 2)}>
      <div className="grow">
        <div className="title">{peak.nameEs ?? peak.name}</div>
        {isNew && <div className="meta accent" style={{ fontWeight: 600 }}>Nueva para ti</div>}
      </div>
      <div style={{ textAlign: "right" }}>
        {peak.ele != null && <div className="num" style={{ fontWeight: 600 }}>{fmtMeters(peak.ele)} m</div>}
        {at != null && <div className="meta num">hacia las {fmtTime(at)}</div>}
      </div>
    </Link>
  );
}

/** El día de la salida: a qué hora llegas a la cima más alta y a la vuelta, y la luz que queda. */
function DayCard({
  points,
  duration,
  ordered,
  departure,
  onDeparture,
}: {
  points: TrackPoint[];
  duration: number;
  ordered: { peak: PeakRef; time: number | null }[];
  departure: number;
  onDeparture: (ms: number) => void;
}) {
  const end = departure + duration * 1000;
  const start = points[0];
  const sunsetAt = start ? sunset(start, departure) : null;
  const sunriseAt = start ? sunrise(start, departure) : null;
  const late = sunsetAt != null && end > sunsetAt - 30 * 60_000;
  const early = sunriseAt != null && departure < sunriseAt;
  const top = ordered.filter((o) => o.time != null).sort((a, b) => (b.peak.ele ?? 0) - (a.peak.ele ?? 0))[0];
  return (
    <div className="card boxed day-card appear" style={stagger(1)}>
      <div className="day-head">
        <SectionHeader title="El día de la salida" />
        <input
          type="datetime-local"
          className="input"
          aria-label="Día y hora de salida"
          value={toLocalInput(departure)}
          onChange={(e) => {
            const ms = new Date(e.target.value).getTime();
            if (Number.isFinite(ms)) onDeparture(ms);
          }}
        />
      </div>
      <div className="detail-figures num">
        <Figure value={fmtTime(departure)} unit="salida" />
        {top && <Figure value={fmtTime(departure + top.time! * 1000)} unit="cima" />}
        <Figure value={fmtTime(end)} unit="vuelta" />
      </div>
      {sunriseAt != null && sunsetAt != null && (
        <p className="day-note muted">
          <Sunrise size={16} /> Amanece a las {fmtTime(sunriseAt)} y anochece a las {fmtTime(sunsetAt)}
        </p>
      )}
      {late ? (
        <p className="day-note accent">
          <Moon size={16} /> Volverías con poca luz o ya de noche: sal antes o lleva frontal.
        </p>
      ) : early ? (
        <p className="day-note accent">
          <Moon size={16} /> Saldrías antes de que amanezca: lleva frontal.
        </p>
      ) : null}
    </div>
  );
}

/** Lo que se sabe de una ruta diseñada: avisos, terreno, rutas señalizadas y sitios útiles. */
export function RouteStatsSection({ stats }: { stats: RouteStats }) {
  const slopes: [string, string, number][] = [
    ["flat", "Menos del 5 %", 0],
    ["easy", "5-10 %", 1],
    ["moderate", "10-20 %", 2],
    ["hard", "20-30 %", 3],
    ["veryHard", "Más del 30 %", 4],
  ];
  return (
    <section className="route-stats">
      {stats.warnings.length > 0 && (
        <>
          <SectionHeader title="Avisos" />
          <ul className="warnings">
            {stats.warnings.map((w) => (
              <li key={w}>
                <TriangleAlert size={16} className="accent" /> {w}
              </li>
            ))}
          </ul>
        </>
      )}
      <SectionHeader title="Terreno" />
      {stats.minElevation != null && stats.maxElevation != null && (
        <div className="detail-figures small num">
          <Figure value={`${fmtInt(stats.minElevation)} m`} unit="mínima" />
          <Figure value={`${fmtInt(stats.maxElevation)} m`} unit="máxima" />
          <Figure value={`${fmtInt(stats.loss)} m`} unit="bajada" />
        </div>
      )}
      <BreakdownBar
        title="Tipo de camino"
        items={Object.entries(stats.kinds).flatMap(([k, m]) => (WAY_KINDS[k as WayKind] ? [{ label: WAY_KINDS[k as WayKind].title, meters: m, color: WAY_KINDS[k as WayKind].color }] : []))}
      />
      <BreakdownBar
        title="Superficie"
        items={Object.entries(stats.surfaces).flatMap(([k, m]) => (SURFACES[k as Surface] ? [{ label: SURFACES[k as Surface].title, meters: m, color: SURFACES[k as Surface].color }] : []))}
      />
      <BreakdownBar
        title="Dificultad"
        sorted={false}
        items={Object.entries(stats.difficulties)
          .map(([k, m]) => {
            const d = DIFFICULTIES[Number(k.slice(1))] ?? NO_DIFFICULTY;
            return { label: d.code, meters: m, color: d.color };
          })
          .sort((a, b) => a.label.localeCompare(b.label))}
      />
      <BreakdownBar
        title="Pendiente"
        sorted={false}
        items={slopes.map(([k, label, i]) => ({ label, meters: stats.slopes[k] ?? 0, color: SLOPE_COLORS[i]! }))}
      />
      {stats.privateMeters > 0 && (
        <p className="day-note" style={{ color: RESTRICTED_COLOR, fontWeight: 600 }}>
          {routeDistance(stats.privateMeters)} por caminos privados
        </p>
      )}

      {Object.keys(stats.markedRoutes).length > 0 && (
        <>
          <SectionHeader title="Rutas señalizadas" />
          <div className="list">
            {Object.entries(stats.markedRoutes)
              .sort((a, b) => b[1] - a[1])
              .map(([label, m]) => (
                <div key={label} className="row-item">
                  <Signpost size={18} strokeWidth={1.5} className="accent" />
                  <div className="grow title">{label}</div>
                  <b className="num">{routeDistance(m)}</b>
                </div>
              ))}
          </div>
        </>
      )}

      {stats.places.length > 0 && (
        <>
          <SectionHeader title="En el camino" />
          <div className="list">
            {stats.places.map((p, i) => {
              const kind = PLACE_KINDS[p.kind as PlaceKind] ?? "";
              return (
                <div key={i} className="row-item">
                  <div className="grow">{p.name ? `${p.name} · ${kind.toLowerCase()}` : kind}</div>
                  <span className="num muted">km {p.km.toFixed(1).replace(".", ",")}</span>
                </div>
              );
            })}
          </div>
        </>
      )}
    </section>
  );
}

function RenameDialog({ route, onClose, onSaved }: { route: PlannedRoute; onClose: () => void; onSaved: (r: PlannedRoute) => void }) {
  const [title, setTitle] = useState(route.title ?? "");
  const [error, setError] = useState<Error | null>(null);
  const [saving, setSaving] = useState(false);
  return (
    <Dialog title="Renombrar la ruta" onClose={onClose}>
      <form
        style={{ display: "flex", flexDirection: "column", gap: 16 }}
        onSubmit={async (e) => {
          e.preventDefault();
          setSaving(true);
          try {
            onSaved((await api.renamePlannedRoute(route.id, title.trim())).route);
          } catch (err) {
            setError(err as Error);
          } finally {
            setSaving(false);
          }
        }}
      >
        <div className="field">
          <label htmlFor="route-title">Nombre</label>
          <input id="route-title" className="input" maxLength={120} autoFocus value={title} onChange={(e) => setTitle(e.target.value)} />
        </div>
        {error && <ErrorBox error={error} />}
        <div className="actions">
          <button type="button" className="btn secondary" onClick={onClose}>
            Cancelar
          </button>
          <button className="btn primary" disabled={saving}>
            Guardar
          </button>
        </div>
      </form>
    </Dialog>
  );
}
