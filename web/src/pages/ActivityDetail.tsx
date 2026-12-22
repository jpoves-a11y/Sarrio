import { useEffect, useMemo, useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { ArrowLeft, Lock, Globe, Users, Pencil, Trash2, MountainSnow, Play, Download } from "lucide-react";
import { api } from "../api/api";
import type { ActivityDetail, Visibility } from "../api/types";
import { useSession } from "../auth/session";
import { Dialog, ErrorBox, Loading, SectionHeader, Segmented, StatRow, stagger, useToast } from "../design/components";
import { ElevationProfile } from "../design/ElevationProfile";
import { analyze, slopeColor, type Analysis } from "../kit/analysis";
import { sportTitle } from "../kit/sport";
import type { TrackPoint } from "../kit/types";
import { fmtDateTime, fmtDuration, fmtHours, fmtInt, fmtKm, fmtMeters, fmtTime } from "../lib/format";
import { segmentsFrom } from "../lib/track";
import { useAsync } from "../lib/useAsync";
import { RouteMap } from "../map/RouteMap";
import { cancelPrefetch, prefetchFlight } from "../map/prefetch";
import { pointDistance } from "../kit/geo";
import { downloadText, slug, toGPX } from "../kit/gpxExport";

export const VISIBILITY: Record<Visibility, { label: string; icon: typeof Lock }> = {
  private: { label: "Solo yo", icon: Lock },
  friends: { label: "Amigos", icon: Users },
  public: { label: "Todos", icon: Globe },
};

export function ActivityDetailPage() {
  const { id = "" } = useParams();
  const detail = useAsync(() => api.activity(id), [id]);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  return <ActivityView detail={detail.data!} onChange={(d) => detail.setData(d)} />;
}

function ActivityView({ detail, onChange }: { detail: ActivityDetail; onChange: (d: ActivityDetail) => void }) {
  const { me } = useSession();
  const navigate = useNavigate();
  const { activity, ascents } = detail;
  const mine = me?.id === activity.userId;
  const segments = useMemo(() => segmentsFrom(detail.track, activity.startAt), [detail.track, activity.startAt]);
  const points = useMemo(() => segments.flat(), [segments]);
  // A los 3 s mirando la salida, su vuelo se precarga en segundo plano (la app espera 4 s)
  useEffect(() => {
    if (points.length < 2) return;
    const key = `act:${activity.id}`;
    const t = setTimeout(() => prefetchFlight(key, points, ascents.map((a) => a.peak)), 3000);
    return () => {
      clearTimeout(t);
      cancelPrefetch(`flight:${key}`);
    };
  }, [activity.id, points, ascents]);
  const analysis = useMemo(() => (points.length >= 2 ? analyze(points) : null), [points]);
  const [hover, setHover] = useState<TrackPoint | null>(null);
  const [editing, setEditing] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [toast, showToast] = useToast();

  const maxEle = points.reduce<number | null>((m, p) => (p.ele != null && (m == null || p.ele > m) ? p.ele : m), null);
  // El punto de la ruta más cercano a cada cima, para marcarla en el perfil
  const summitIndices = ascents.map((a) => {
    let best = 0, bestD = Infinity;
    points.forEach((p, i) => {
      const d = pointDistance(p, { lat: a.peak.lat, lon: a.peak.lon });
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    });
    return { index: best, name: a.peak.nameEs ?? a.peak.name };
  });
  const VisIcon = VISIBILITY[activity.visibility].icon;

  return (
    <div className="page">
      <button className="btn ghost small back" onClick={() => navigate(-1)}>
        <ArrowLeft size={16} /> Volver
      </button>
      <header className="detail-head appear">
        <div className="eyebrow muted">
          {sportTitle(activity.sportType)} · {fmtDateTime(activity.startAt)}
        </div>
        <h1>{activity.title ?? sportTitle(activity.sportType)}</h1>
        <div className="detail-meta">
          <span className="chip">
            <VisIcon /> {VISIBILITY[activity.visibility].label}
          </span>
          {points.length >= 2 && (
            <Link to={`/actividad/${activity.id}/vuelo`} className="btn primary small">
              <Play size={15} /> Ver en 3D
            </Link>
          )}
          {mine && points.length >= 2 && (
            <button
              className="btn secondary small"
              onClick={() => {
                const name = activity.title ?? sportTitle(activity.sportType);
                downloadText(toGPX({ name, segments, type: activity.sportType, withTimes: true }), `${slug(name)}.gpx`);
                showToast("GPX descargado");
              }}
            >
              <Download size={15} /> GPX
            </button>
          )}
          {mine && (
            <>
              <button className="btn ghost small" onClick={() => setEditing(true)}>
                <Pencil size={15} /> Editar
              </button>
              <button className="btn danger small" onClick={() => setConfirmDelete(true)}>
                <Trash2 size={15} /> Borrar
              </button>
            </>
          )}
        </div>
      </header>

      {points.length >= 2 ? (
        <RouteMap segments={segments} summits={ascents.map((a) => a.peak)} highlight={hover} onSummitClick={(p) => navigate(`/pico/${p.id}`)} />
      ) : (
        <div className="card boxed muted">Esta salida no tiene ruta GPS.</div>
      )}

      <div className="detail-grid">
        <div>
          <div className="card boxed stats-card appear" style={stagger(1)}>
            <StatRow
              stats={[
                { label: "Distancia", value: fmtKm(activity.distanceM), unit: "km" },
                { label: "Desnivel", value: fmtMeters(activity.elevGainM), unit: "m" },
                { label: "Tiempo", value: activity.durationS ? fmtHours(activity.durationS) : "—" },
              ]}
            />
            <div className="divider" />
            <StatRow
              stats={[
                { label: "Cimas", value: fmtInt(ascents.length) },
                { label: "Máx.", value: maxEle != null ? fmtMeters(maxEle) : "—", unit: maxEle != null ? "m" : undefined },
                { label: "En movimiento", value: analysis?.movingSeconds ? fmtHours(analysis.movingSeconds) : "—" },
              ]}
            />
          </div>

          {points.some((p) => p.ele != null) && (
            <>
              <SectionHeader title="Perfil" />
              <ElevationProfile points={points} summits={summitIndices} onHover={(i) => setHover(i == null ? null : (points[i] ?? null))} />
            </>
          )}

          {analysis && <AnalysisSection analysis={analysis} />}
        </div>

        <aside>
          <SectionHeader title="Cimas alcanzadas" />
          {ascents.length === 0 ? (
            <p className="muted" style={{ fontSize: 14 }}>En esta salida no se ha detectado ninguna cima.</p>
          ) : (
            <div className="list">
              {ascents.map((a, i) => (
                <Link key={a.id} to={`/pico/${a.peak.id}`} className="row-item link appear" style={stagger(i + 2)}>
                  <MountainSnow size={20} strokeWidth={1.4} className="accent" />
                  <div className="grow">
                    <div className="title">{a.peak.nameEs ?? a.peak.name}</div>
                    <div className="meta">{[a.peak.range, fmtTime(a.summitedAt)].filter(Boolean).join(" · ")}</div>
                  </div>
                  <span className="num" style={{ fontWeight: 600 }}>
                    {a.peak.ele != null ? `${fmtMeters(a.peak.ele)} m` : ""}
                  </span>
                </Link>
              ))}
            </div>
          )}
        </aside>
      </div>

      {editing && (
        <EditDialog
          detail={detail}
          onClose={() => setEditing(false)}
          onSaved={(d) => {
            onChange(d);
            setEditing(false);
            showToast("Guardado");
          }}
        />
      )}
      {confirmDelete && (
        <Dialog title="¿Borrar esta salida?" onClose={() => setConfirmDelete(false)}>
          <p className="muted">Se borran la ruta y sus cimas. No se puede deshacer.</p>
          <div className="actions">
            <button className="btn secondary" onClick={() => setConfirmDelete(false)}>
              Cancelar
            </button>
            <button
              className="btn primary"
              style={{ background: "var(--danger)", boxShadow: "none" }}
              onClick={async () => {
                await api.deleteActivity(activity.id);
                navigate("/cumbres", { replace: true });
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

function EditDialog({ detail, onClose, onSaved }: { detail: ActivityDetail; onClose: () => void; onSaved: (d: ActivityDetail) => void }) {
  const [title, setTitle] = useState(detail.activity.title ?? "");
  const [visibility, setVisibility] = useState<Visibility>(detail.activity.visibility);
  const [error, setError] = useState<Error | null>(null);
  const [saving, setSaving] = useState(false);
  return (
    <Dialog title="Editar salida" onClose={onClose}>
      <div style={{ display: "flex", flexDirection: "column", gap: 16 }}>
        <div className="field">
          <label htmlFor="title">Título</label>
          <input id="title" className="input" maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} />
        </div>
        <div className="field">
          <label>Quién la ve</label>
          <Segmented
            value={visibility}
            onChange={setVisibility}
            options={(Object.keys(VISIBILITY) as Visibility[]).map((v) => ({ value: v, label: VISIBILITY[v].label }))}
          />
        </div>
        {error && <ErrorBox error={error} />}
      </div>
      <div className="actions">
        <button className="btn secondary" onClick={onClose}>
          Cancelar
        </button>
        <button
          className="btn primary"
          disabled={saving}
          onClick={async () => {
            setSaving(true);
            try {
              const r = await api.updateActivity(detail.activity.id, { title: title.trim(), visibility });
              onSaved({ ...detail, activity: r.activity, ascents: r.ascents });
            } catch (e) {
              setError(e as Error);
            } finally {
              setSaving(false);
            }
          }}
        >
          Guardar
        </button>
      </div>
    </Dialog>
  );
}

/** Análisis (como `ActivityAnalysisSection`): pendiente, ritmo de subida y parciales por km. */
function AnalysisSection({ analysis }: { analysis: Analysis }) {
  const [tab, setTab] = useState<"slope" | "pace" | "splits">("slope");
  const b = analysis.buckets;
  const total = Math.max(1, b.flat + b.easy + b.moderate + b.hard + b.veryHard);
  const rows: [string, number, number][] = [
    ["Llano · <5 %", b.flat, 2],
    ["Suave · 5-10 %", b.easy, 7],
    ["Media · 10-20 %", b.moderate, 15],
    ["Dura · 20-30 %", b.hard, 25],
    ["Muy dura · >30 %", b.veryHard, 35],
  ];
  return (
    <section>
      <SectionHeader
        title="Análisis"
        trailing={
          <Segmented
            value={tab}
            onChange={setTab}
            options={[
              { value: "slope", label: "Pendiente" },
              { value: "pace", label: "Ritmo" },
              { value: "splits", label: "Parciales" },
            ]}
          />
        }
      />
      {tab === "slope" && (
        <div className="analysis">
          {analysis.hardest && analysis.hardest.grade >= 5 && (
            <p className="hardest">
              <b className="num" style={{ color: slopeColor(analysis.hardest.grade) }}>
                {Math.round(analysis.hardest.grade)} %
              </b>{" "}
              <span className="muted">
                en {fmtInt(analysis.hardest.length)} m: el tramo más duro, en el km {fmtKm(analysis.hardest.start)}
              </span>
            </p>
          )}
          {rows.map(([label, meters, grade]) => (
            <div className="slope-row" key={label}>
              <span className="slope-label">{label}</span>
              <div className="slope-track">
                <div className="slope-bar" style={{ width: `${(meters / total) * 100}%`, background: slopeColor(grade) }} />
              </div>
              <span className="num muted slope-value">
                {fmtKm(meters)} km · {Math.round((meters / total) * 100)} %
              </span>
            </div>
          ))}
        </div>
      )}
      {tab === "pace" && (
        <div className="analysis">
          {analysis.rates.length ? (
            <>
              <div className="figures">
                {analysis.bestClimb15 != null && (
                  <div className="stat">
                    <div className="value">{fmtInt(analysis.bestClimb15)}</div>
                    <div className="label">m/h · mejor 15 min</div>
                  </div>
                )}
                {analysis.movingSeconds != null && (
                  <div className="stat">
                    <div className="value">{fmtDuration(analysis.movingSeconds)}</div>
                    <div className="label">en movimiento</div>
                  </div>
                )}
                {analysis.stoppedSeconds != null && analysis.stoppedSeconds > 60 && (
                  <div className="stat">
                    <div className="value">{fmtDuration(analysis.stoppedSeconds)}</div>
                    <div className="label">parado</div>
                  </div>
                )}
              </div>
              <RateChart rates={analysis.rates} />
            </>
          ) : (
            <p className="muted">Sin horas en la ruta no se puede calcular el ritmo.</p>
          )}
        </div>
      )}
      {tab === "splits" && (
        <table className="table num">
          <thead>
            <tr>
              <th>Km</th>
              <th>Tiempo</th>
              <th>Sube</th>
              <th>Baja</th>
            </tr>
          </thead>
          <tbody>
            {analysis.splits.map((s) => (
              <tr key={s.km}>
                <td>{s.km}</td>
                <td>{s.seconds != null ? fmtDuration(s.seconds) : "—"}</td>
                <td>+{fmtInt(s.gain)} m</td>
                <td>−{fmtInt(s.loss)} m</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}

/** Velocidad vertical (m/h) en ventanas de 5 min: una línea con su cero y cifra al pasar. */
function RateChart({ rates }: { rates: { time: number; rate: number }[] }) {
  const [hover, setHover] = useState<number | null>(null);
  const W = 1000, H = 160, top = 10, bottom = 20;
  const maxT = rates.at(-1)!.time || 1;
  const hi = Math.max(200, ...rates.map((r) => r.rate));
  const lo = Math.min(0, ...rates.map((r) => r.rate));
  const x = (t: number) => (t / maxT) * W;
  const y = (v: number) => top + (1 - (v - lo) / (hi - lo)) * (H - top - bottom);
  const d = rates.map((r, i) => `${i ? "L" : "M"}${x(r.time)},${y(r.rate)}`).join(" ");
  const h = hover != null ? rates[hover]! : null;
  return (
    <div className="profile">
      <svg
        viewBox={`0 0 ${W} ${H}`}
        preserveAspectRatio="none"
        style={{ height: H }}
        role="img"
        aria-label="Velocidad vertical a lo largo de la salida"
        onMouseMove={(e) => {
          const rect = e.currentTarget.getBoundingClientRect();
          const t = ((e.clientX - rect.left) / rect.width) * maxT;
          let best = 0;
          rates.forEach((r, i) => Math.abs(r.time - t) < Math.abs(rates[best]!.time - t) && (best = i));
          setHover(best);
        }}
        onMouseLeave={() => setHover(null)}
      >
        <line x1={0} x2={W} y1={y(0)} y2={y(0)} className="axis" vectorEffect="non-scaling-stroke" />
        <path d={d} fill="none" stroke="var(--accent)" strokeWidth={2} vectorEffect="non-scaling-stroke" strokeLinejoin="round" />
        {h && <line x1={x(h.time)} x2={x(h.time)} y1={top} y2={H - bottom} className="crosshair" vectorEffect="non-scaling-stroke" />}
      </svg>
      {h && (
        <div className="profile-tip num" style={{ left: `clamp(48px, ${(x(h.time) / W) * 100}%, calc(100% - 48px))` }}>
          <b>{fmtInt(h.rate)} m/h</b>
          <span>min {Math.round(h.time / 60)}</span>
        </div>
      )}
    </div>
  );
}
