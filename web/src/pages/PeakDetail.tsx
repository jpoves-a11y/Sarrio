import { useState } from "react";
import { Link, useLocation, useNavigate, useParams } from "react-router";
import { ArrowLeft, Flag, Plus, Route as RouteIcon } from "lucide-react";
import { api } from "../api/api";
import type { PeakRef } from "../api/types";
import { Dialog, ErrorBox, Loading, SectionHeader, StatRow, stagger, useToast } from "../design/components";
import { fmtDate, fmtDateShort, fmtInt, fmtMeters, fmtTime } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { mapboxgl } from "../map/mapbox";
import { addSurroundingPeaks, peakMarkerElement } from "../map/RouteMap";
import { TerrainMap } from "../map/TerrainMap";
import { BadgeMedal } from "./badges";
import { TrailPrefetch } from "../designer/TrailPrefetch";

/**
 * La ficha de un pico (como `PeakDetailView`): su relieve en 3D con los picos de alrededor y tus
 * ascensiones. Sirve para cualquier pico, también los que aún no has subido (desde el buscador).
 */
export function PeakDetail() {
  const { peakId = "" } = useParams();
  const id = Number(peakId);
  const location = useLocation();
  const navigate = useNavigate();
  const fromState = (location.state as { peak?: PeakRef } | null)?.peak;
  const library = useAsync(() => api.library(), []);
  const remote = useAsync(() => (fromState?.id === id ? Promise.resolve(fromState) : api.peak(id).catch(() => null)), [id]);
  const [adding, setAdding] = useState(false);
  const [toast, showToast] = useToast();

  if ((library.loading && !library.data) || (remote.loading && !remote.data)) return <Loading />;
  if (library.error) return <div className="page"><ErrorBox error={library.error} retry={library.reload} /></div>;

  const ascents = library.data!.ascents.filter((a) => a.peak.id === id).sort((a, b) => b.summitedAt - a.summitedAt);
  const peak: PeakRef | null | undefined = ascents[0]?.peak ?? remote.data;
  if (!peak) return <div className="page"><ErrorBox error={new Error("No encontramos ese pico.")} /></div>;
  const first = ascents.at(-1);

  return (
    <div className="page">
      <TrailPrefetch point={peak} />
      <button className="btn ghost small back" onClick={() => navigate(-1)}>
        <ArrowLeft size={16} /> Volver
      </button>
      <TerrainMap
        key={peak.id}
        lookControl
        className="rounded appear"
        style={{ height: 480 }}
        center={[peak.lon, peak.lat]}
        zoom={13.4}
        pitch={64}
        bearing={-25}
        look={{ exaggeration: 1.4 }}
        onReady={(map) => {
          new mapboxgl.Marker({ element: peakMarkerElement(peak), anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
          void addSurroundingPeaks(map, [{ lat: peak.lat, lon: peak.lon }], [{ lat: peak.lat, lon: peak.lon }], (p) =>
            navigate(`/pico/${p.id}`, { state: { peak: p } }),
          );
          // Una vuelta lenta hasta que se toque el mapa
          let spinning = true;
          map.on("mousedown", () => (spinning = false));
          map.on("touchstart", () => (spinning = false));
          map.on("wheel", () => (spinning = false));
          let bearing = map.getBearing();
          const spin = () => {
            if (!spinning || !map.getContainer().isConnected) return;
            bearing += 0.04;
            map.setBearing(bearing);
            requestAnimationFrame(spin);
          };
          requestAnimationFrame(spin);
        }}
      />
      <div className="peak-sheet card boxed appear" style={stagger(1)}>
        <div className="peak-sheet-head">
          <div>
            <div className="eyebrow muted">{peak.range ?? "Cima"}</div>
            <h1>{peak.nameEs ?? peak.name}</h1>
            {peak.nameEs && peak.nameEs !== peak.name && <div className="muted">{peak.name}</div>}
          </div>
          <div className="peak-actions">
            <Link to="/disenar" state={{ peak }} className="btn primary small">
              <RouteIcon size={15} /> Diseñar una ruta hasta aquí
            </Link>
            <button className="btn secondary small" onClick={() => setAdding(true)}>
              <Plus size={15} /> Añadir cumbre a mano
            </button>
          </div>
        </div>
        <div style={{ marginTop: 16 }}>
          <StatRow
            stats={[
              { label: "Altitud", value: peak.ele != null ? fmtMeters(peak.ele) : "—", unit: peak.ele != null ? "m" : undefined },
              { label: "Veces", value: fmtInt(ascents.length) },
              { label: ascents.length ? "Primera vez" : "Aún no", value: first ? fmtDateShort(first.summitedAt) : "Pendiente" },
            ]}
          />
        </div>
      </div>

      {ascents.length > 0 && (
        <>
          <SectionHeader title={ascents.length === 1 ? "Tu ascensión" : `Tus ${ascents.length} ascensiones`} />
          <div className="list">
            {ascents.map((a, i) => {
              const row = (
                <>
                  <Flag size={18} strokeWidth={1.4} className="accent" />
                  <div className="grow">
                    <div className="title">{fmtDate(a.summitedAt)}</div>
                    <div className="meta">
                      {a.activityId ? `A las ${fmtTime(a.summitedAt)}` : "Añadida a mano"}
                      {a.note ? ` · ${a.note}` : ""}
                    </div>
                  </div>
                </>
              );
              return a.activityId ? (
                <Link key={a.id} to={`/actividad/${a.activityId}`} className="row-item link appear" style={stagger(i)}>
                  {row}
                  <span className="accent" style={{ fontSize: 13, fontWeight: 500 }}>Ver salida</span>
                </Link>
              ) : (
                <div key={a.id} className="row-item">
                  {row}
                </div>
              );
            })}
          </div>
        </>
      )}

      {adding && (
        <ManualAscentDialog
          peak={peak}
          onClose={() => setAdding(false)}
          onAdded={(badges) => {
            setAdding(false);
            library.reload();
            showToast(badges.length ? `Cumbre añadida. Emblema nuevo: ${badges.map((b) => b.name).join(", ")}` : "Cumbre añadida");
          }}
        />
      )}
      {toast}
    </div>
  );
}

/** Una cumbre sin ruta (las antiguas de las que no hay GPX), con su fecha y una nota. */
function ManualAscentDialog({ peak, onClose, onAdded }: { peak: PeakRef; onClose: () => void; onAdded: (badges: { id: string; name: string; tier: string; icon: string }[]) => void }) {
  const today = new Date().toISOString().slice(0, 10);
  const [date, setDate] = useState(today);
  const [time, setTime] = useState("12:00");
  const [note, setNote] = useState("");
  const [error, setError] = useState<Error | null>(null);
  const [saving, setSaving] = useState(false);
  const [badges, setBadges] = useState<{ id: string; name: string; tier: string; icon: string }[] | null>(null);

  const save = async () => {
    setSaving(true);
    setError(null);
    try {
      const at = new Date(`${date}T${time || "12:00"}:00`).getTime();
      const r = await api.addAscent(peak.id, at, note.trim());
      if (r.newBadges?.length) setBadges(r.newBadges);
      else onAdded([]);
    } catch (e) {
      setError(e as Error);
    } finally {
      setSaving(false);
    }
  };

  if (badges) {
    return (
      <Dialog title="Emblema nuevo" onClose={() => onAdded(badges)}>
        <div className="badge-row" style={{ justifyContent: "center" }}>
          {badges.map((b) => (
            <div key={b.id} className="badge-mini">
              <BadgeMedal badge={b} size={96} earned />
              <span>{b.name}</span>
            </div>
          ))}
        </div>
        <div className="actions">
          <button className="btn primary" onClick={() => onAdded(badges)}>
            Seguir
          </button>
        </div>
      </Dialog>
    );
  }

  return (
    <Dialog title={`${peak.nameEs ?? peak.name}, a mano`} onClose={onClose}>
      <p className="muted" style={{ marginBottom: 16 }}>
        Para las cumbres de las que no tienes la ruta. Cuenta para tus emblemas y retos.
      </p>
      <div className="form">
        <div className="grid cols-2" style={{ gap: 12 }}>
          <div className="field">
            <label htmlFor="ad">Día</label>
            <input id="ad" className="input" type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} />
          </div>
          <div className="field">
            <label htmlFor="at">Hora (aproximada)</label>
            <input id="at" className="input" type="time" value={time} onChange={(e) => setTime(e.target.value)} />
          </div>
        </div>
        <div className="field">
          <label htmlFor="an">Nota</label>
          <input id="an" className="input" maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Con quién, por dónde…" />
        </div>
        {error && <ErrorBox error={error} />}
      </div>
      <div className="actions">
        <button className="btn secondary" onClick={onClose}>
          Cancelar
        </button>
        <button className="btn primary" disabled={saving || !date} onClick={save}>
          Añadir
        </button>
      </div>
    </Dialog>
  );
}
