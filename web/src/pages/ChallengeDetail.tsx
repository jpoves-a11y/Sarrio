import { useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { ArrowLeft, Check, MountainSnow } from "lucide-react";
import { api } from "../api/api";
import { Dialog, ErrorBox, Loading, SectionHeader, stagger } from "../design/components";
import { challengeValue, medalIcon, METRIC_TITLE, periodKind, periodText } from "../lib/achievements";
import { fmtDate, fmtMeters, plural } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { useSession } from "../auth/session";
import { mapboxgl } from "../map/mapbox";
import { fitPoints, peakMarkerElement } from "../map/RouteMap";
import { TerrainMap } from "../map/TerrainMap";
import { BadgeMedal } from "./badges";

export function ChallengeDetailPage() {
  const { id = "" } = useParams();
  const navigate = useNavigate();
  const { me } = useSession();
  const detail = useAsync(() => api.challenge(id), [id]);
  const [busy, setBusy] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  const { challenge: c, peaks } = detail.data!;
  const v = challengeValue(c);
  const p = c.progress;
  const done = peaks.filter((x) => x.done).length;

  const toggle = async () => {
    setBusy(true);
    try {
      if (c.joined) await api.leaveChallenge(c.id);
      else await api.joinChallenge(c.id);
      detail.reload();
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="page">
      <button className="btn ghost small back" onClick={() => navigate(-1)}>
        <ArrowLeft size={16} /> Volver
      </button>
      <header className="challenge-head appear">
        <BadgeMedal icon={medalIcon(c)} size={120} earned={!!p?.done || !!c.completedAt} />
        <div className="grow">
          <div className="eyebrow muted">{[c.official ? "Reto oficial" : c.creator ? `De @${c.creator.username}` : null, periodKind(c), periodText(c)].filter(Boolean).join(" · ")}</div>
          <h1>{c.title}</h1>
          {c.description && <p className="muted" style={{ marginTop: 4 }}>{c.description}</p>}
          <div className="challenge-actions">
            <button className={`btn ${c.joined ? "secondary" : "primary"}`} disabled={busy} onClick={toggle}>
              {c.joined ? "Salir del reto" : "Unirme"}
            </button>
            {c.creatorId === me?.id && (
              <button className="btn danger" onClick={() => setConfirmDelete(true)}>
                Borrar
              </button>
            )}
            {c.participants != null && <span className="muted">{plural(c.participants, "persona dentro", "personas dentro")}</span>}
          </div>
        </div>
      </header>

      {c.joined && p && (
        <div className="card boxed appear" style={{ ...stagger(1), marginTop: 24 }}>
          <div className="label muted" style={{ fontSize: 12, fontWeight: 500 }}>
            {c.kind === "peaks" ? "Cimas hechas" : METRIC_TITLE[c.metric ?? "summits"]}
          </div>
          <div>
            <span className="hero-value num">{v.value}</span> <span className="muted num" style={{ fontSize: 17 }}>/ {v.target} {v.unit}</span>
          </div>
          <div className="progress">
            <div className="bar" style={{ width: `${Math.min(1, p.fraction) * 100}%` }} />
          </div>
          {c.completedAt && <p className="accent" style={{ marginTop: 10, fontWeight: 600 }}>Completado el {fmtDate(c.completedAt)}</p>}
        </div>
      )}

      {peaks.length > 0 && (
        <>
          <SectionHeader title={`${done} de ${peaks.length} cimas`} />
          <TerrainMap
        lookControl
            className="rounded"
            style={{ height: 420, marginBottom: 16 }}
            look={{ places: false }}
            onReady={(map) => {
              for (const peak of peaks) {
                const el = peakMarkerElement(peak, () => navigate(`/pico/${peak.id}`, { state: { peak } }));
                if (!peak.done) el.classList.add("pending");
                new mapboxgl.Marker({ element: el, anchor: "bottom" }).setLngLat([peak.lon, peak.lat]).addTo(map);
              }
              fitPoints(map, peaks, { padding: 80 });
            }}
          />
          <div className="grid auto">
            {peaks.map((peak, i) => (
              <Link key={peak.id} to={`/pico/${peak.id}`} state={{ peak }} className={`peak-card pressable appear ${peak.done ? "" : "todo"}`} style={stagger(i)}>
                <div className="peak-card-top">
                  <MountainSnow size={18} strokeWidth={1.4} className={peak.done ? "accent" : "muted"} />
                  {peak.done && <Check size={16} className="accent" />}
                </div>
                <div className="peak-name">{peak.nameEs ?? peak.name}</div>
                <div className="peak-ele num">{peak.ele != null ? `${fmtMeters(peak.ele)} m` : "—"}</div>
              </Link>
            ))}
          </div>
        </>
      )}

      {confirmDelete && (
        <Dialog title="¿Borrar el reto?" onClose={() => setConfirmDelete(false)}>
          <p className="muted">Se borra para todos los que están dentro.</p>
          <div className="actions">
            <button className="btn secondary" onClick={() => setConfirmDelete(false)}>
              Cancelar
            </button>
            <button
              className="btn primary"
              style={{ background: "var(--danger)", boxShadow: "none" }}
              onClick={async () => {
                await api.deleteChallenge(c.id);
                navigate("/logros", { replace: true });
              }}
            >
              Borrar
            </button>
          </div>
        </Dialog>
      )}
    </div>
  );
}
