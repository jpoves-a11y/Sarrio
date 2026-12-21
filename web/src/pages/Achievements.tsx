import { useMemo, useState } from "react";
import { Link } from "react-router";
import { Plus, Search, Users, X } from "lucide-react";
import { api } from "../api/api";
import type { Badge, Challenge, ChallengeMetric, NewChallenge, PeakRef, Visibility } from "../api/types";
import { Dialog, ErrorBox, Loading, PageHead, SectionHeader, Segmented, stagger } from "../design/components";
import { badgeProgressText, challengeValue, CREATABLE, medalIcon, METRIC_TITLE, METRIC_UNIT, periodKind, periodText, TIER_TITLE } from "../lib/achievements";
import { fmtDate, fmtInt, fmtMeters, plural } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { BadgeMedal } from "./badges";
import { VISIBILITY } from "./ActivityDetail";

/** Logros: emblemas y retos (como la pestaña Logros de la app). */
export function Achievements() {
  const [tab, setTab] = useState<"badges" | "challenges">("badges");
  return (
    <div className="page">
      <PageHead
        title="Logros"
        actions={
          <Segmented
            value={tab}
            onChange={setTab}
            options={[
              { value: "badges", label: "Emblemas" },
              { value: "challenges", label: "Retos" },
            ]}
          />
        }
      />
      {tab === "badges" ? <Badges /> : <Challenges />}
    </div>
  );
}

function Badges() {
  const catalog = useAsync(() => api.badges(), []);
  const [open, setOpen] = useState<Badge | null>(null);
  const groups = useMemo(() => {
    const out = new Map<string, Badge[]>();
    for (const b of catalog.data?.badges ?? []) {
      const key = b.tier === "legend" ? "Leyendas" : b.category;
      out.set(key, [...(out.get(key) ?? []), b]);
    }
    // Leyendas primero, como en la app
    return [...out.entries()].sort(([a], [b]) => (a === "Leyendas" ? -1 : b === "Leyendas" ? 1 : 0));
  }, [catalog.data]);

  if (catalog.loading && !catalog.data) return <Loading />;
  if (catalog.error) return <ErrorBox error={catalog.error} retry={catalog.reload} />;
  const c = catalog.data!;
  const last = c.badges.filter((b) => b.earnedAt).sort((a, b) => b.earnedAt! - a.earnedAt!)[0];

  return (
    <>
      <div className="badges-hero appear">
        <span className="hero-value num">{fmtInt(c.earned)}</span>
        <span className="muted" style={{ fontSize: 17, fontWeight: 500 }}>
          de {fmtInt(c.total)} emblemas
        </span>
        {last && (
          <span className="muted" style={{ marginLeft: "auto", fontSize: 13 }}>
            Último: {last.name} · {fmtDate(last.earnedAt!)}
          </span>
        )}
      </div>
      {groups.map(([title, badges]) => (
        <section key={title}>
          <SectionHeader title={title} trailing={<span className="muted num">{badges.filter((b) => b.earnedAt).length} / {badges.length}</span>} />
          <div className="medal-grid">
            {badges.map((b, i) => (
              <button key={b.id} className="medal-cell pressable appear" style={stagger(i)} onClick={() => setOpen(b)}>
                <BadgeMedal badge={b} size={84} earned={!!b.earnedAt} progress={b.progress ? b.progress.value / Math.max(1, b.progress.target) : null} />
                <span className="name">{b.name}</span>
                {!b.earnedAt && badgeProgressText(b) && <span className="muted num small">{badgeProgressText(b)}</span>}
              </button>
            ))}
          </div>
        </section>
      ))}
      {open && (
        <Dialog title={open.name} onClose={() => setOpen(null)}>
          <div className="badge-detail">
            <BadgeMedal badge={open} size={168} earned={!!open.earnedAt} progress={open.progress ? open.progress.value / Math.max(1, open.progress.target) : null} />
            <div className="eyebrow muted">
              {TIER_TITLE[open.tier]} · {open.category}
            </div>
            <p>{open.description}</p>
            {open.earnedAt ? (
              <p className="muted">
                Conseguido el {fmtDate(open.earnedAt)}
                {open.activityId && (
                  <>
                    {" · "}
                    <Link className="accent" to={`/actividad/${open.activityId}`}>
                      ver la salida
                    </Link>
                  </>
                )}
              </p>
            ) : badgeProgressText(open) ? (
              <p className="muted num">Llevas {badgeProgressText(open)}</p>
            ) : (
              <p className="muted">Aún no lo tienes.</p>
            )}
          </div>
        </Dialog>
      )}
    </>
  );
}

function Challenges() {
  const [scope, setScope] = useState<"featured" | "joined" | "mine">("featured");
  const list = useAsync(() => api.challenges(scope), [scope]);
  const [creating, setCreating] = useState(false);
  return (
    <>
      <div className="shelf-bar" style={{ justifyContent: "space-between" }}>
        <Segmented
          value={scope}
          onChange={setScope}
          options={[
            { value: "featured", label: "Destacados" },
            { value: "joined", label: "Los míos" },
            { value: "mine", label: "Creados por mí" },
          ]}
        />
        <button className="btn primary small" onClick={() => setCreating(true)}>
          <Plus /> Crear reto
        </button>
      </div>
      {list.loading && !list.data ? (
        <Loading />
      ) : list.error ? (
        <ErrorBox error={list.error} retry={list.reload} />
      ) : list.data!.length === 0 ? (
        <p className="muted" style={{ padding: "32px 0" }}>
          {scope === "featured" ? "No hay retos destacados ahora mismo." : scope === "joined" ? "Aún no te has unido a ningún reto." : "Aún no has creado ningún reto."}
        </p>
      ) : (
        <div className="grid cols-2" style={{ marginTop: 12 }}>
          {list.data!.map((c, i) => (
            <ChallengeCard key={c.id} challenge={c} index={i} />
          ))}
        </div>
      )}
      {creating && <CreateChallenge onClose={() => setCreating(false)} onCreated={() => { setCreating(false); setScope("mine"); list.reload(); }} />}
    </>
  );
}

export function ChallengeCard({ challenge: c, index = 0 }: { challenge: Challenge; index?: number }) {
  const v = challengeValue(c);
  const p = c.progress;
  return (
    <Link to={`/logros/retos/${c.id}`} className="challenge-card pressable appear" style={stagger(index)}>
      <BadgeMedal icon={medalIcon(c)} size={64} earned={!!p?.done || !!c.completedAt} />
      <div className="grow">
        <div className="title">{c.title}</div>
        <div className="meta muted">
          {[periodKind(c), periodText(c), c.participants ? plural(c.participants, "persona", "personas") : null].filter(Boolean).join(" · ")}
        </div>
        {c.joined && p && (
          <>
            <div className="progress">
              <div className="bar" style={{ width: `${Math.min(1, p.fraction) * 100}%` }} />
            </div>
            <div className="num" style={{ fontSize: 13, marginTop: 4 }}>
              <b>{v.value}</b> <span className="muted">/ {v.target} {v.unit}</span>
            </div>
          </>
        )}
      </div>
    </Link>
  );
}

/** Crear un reto propio: de meta (desnivel, distancia…) o de una lista de cimas. */
function CreateChallenge({ onClose, onCreated }: { onClose: () => void; onCreated: () => void }) {
  const [kind, setKind] = useState<"metric" | "peaks">("metric");
  const [title, setTitle] = useState("");
  const [metric, setMetric] = useState<ChallengeMetric>("elevation_gain");
  const [target, setTarget] = useState("");
  const [startsAt, setStartsAt] = useState("");
  const [endsAt, setEndsAt] = useState("");
  const [visibility, setVisibility] = useState<Visibility>("friends");
  const [peaks, setPeaks] = useState<PeakRef[]>([]);
  const [query, setQuery] = useState("");
  const results = useAsync(() => (query.trim().length >= 2 ? api.searchPeaks(query.trim(), 8) : Promise.resolve([])), [query]);
  const [error, setError] = useState<Error | null>(null);
  const [saving, setSaving] = useState(false);

  const valid = title.trim().length >= 2 && (kind === "metric" ? Number(target) > 0 : peaks.length > 0);
  const submit = async () => {
    setSaving(true);
    setError(null);
    const body: NewChallenge = { kind, title: title.trim(), visibility };
    if (kind === "metric") {
      body.metric = metric;
      body.target = metric === "distance" ? Number(target) * 1000 : Number(target);
      if (startsAt) body.startsAt = new Date(`${startsAt}T00:00:00`).getTime();
      if (endsAt) body.endsAt = new Date(`${endsAt}T23:59:59`).getTime();
    } else body.peakIds = peaks.map((p) => p.id);
    try {
      await api.createChallenge(body);
      onCreated();
    } catch (e) {
      setError(e as Error);
    } finally {
      setSaving(false);
    }
  };

  return (
    <Dialog title="Crear un reto" onClose={onClose}>
      <div className="form">
        <Segmented
          value={kind}
          onChange={setKind}
          options={[
            { value: "metric", label: "Una meta" },
            { value: "peaks", label: "Una lista de cimas" },
          ]}
        />
        <div className="field">
          <label htmlFor="ct">Nombre</label>
          <input id="ct" className="input" maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} placeholder={kind === "metric" ? "Un Everest este verano" : "Los tresmiles de Benasque"} />
        </div>
        {kind === "metric" ? (
          <>
            <div className="grid cols-2" style={{ gap: 12 }}>
              <div className="field">
                <label htmlFor="cm">Qué se cuenta</label>
                <select id="cm" className="select" value={metric} onChange={(e) => setMetric(e.target.value as ChallengeMetric)}>
                  {CREATABLE.map((m) => (
                    <option key={m} value={m}>
                      {METRIC_TITLE[m]}
                    </option>
                  ))}
                </select>
              </div>
              <div className="field">
                <label htmlFor="cg">Meta ({METRIC_UNIT[metric]})</label>
                <input id="cg" className="input num" type="number" min={1} value={target} onChange={(e) => setTarget(e.target.value)} />
              </div>
              <div className="field">
                <label htmlFor="cs">Desde (opcional)</label>
                <input id="cs" className="input" type="date" value={startsAt} onChange={(e) => setStartsAt(e.target.value)} />
              </div>
              <div className="field">
                <label htmlFor="ce">Hasta (opcional)</label>
                <input id="ce" className="input" type="date" value={endsAt} onChange={(e) => setEndsAt(e.target.value)} />
              </div>
            </div>
          </>
        ) : (
          <div className="field">
            <label htmlFor="cq">Cimas</label>
            <div className="search-box">
              <Search size={16} />
              <input id="cq" className="input" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Busca un pico" />
            </div>
            {(results.data ?? []).filter((r) => !peaks.some((p) => p.id === r.id)).map((r) => (
              <button key={r.id} className="row-item link" style={{ width: "100%", textAlign: "left", border: 0, background: "none" }} onClick={() => setPeaks((p) => [...p, r])}>
                <div className="grow">
                  <div className="title">{r.nameEs ?? r.name}</div>
                  <div className="meta">{[r.range, r.ele != null ? `${fmtMeters(r.ele)} m` : null].filter(Boolean).join(" · ")}</div>
                </div>
                <Plus size={16} className="accent" />
              </button>
            ))}
            {peaks.length > 0 && (
              <div className="summit-tags">
                {peaks.map((p) => (
                  <button key={p.id} className="chip accent" style={{ border: 0, cursor: "pointer" }} onClick={() => setPeaks((list) => list.filter((x) => x.id !== p.id))}>
                    {p.nameEs ?? p.name} <X size={12} />
                  </button>
                ))}
              </div>
            )}
          </div>
        )}
        <div className="field">
          <label>Quién lo ve</label>
          <Segmented value={visibility} onChange={setVisibility} options={(Object.keys(VISIBILITY) as Visibility[]).map((v) => ({ value: v, label: VISIBILITY[v].label }))} />
        </div>
        {error && <ErrorBox error={error} />}
      </div>
      <div className="actions">
        <button className="btn secondary" onClick={onClose}>
          Cancelar
        </button>
        <button className="btn primary" disabled={!valid || saving} onClick={submit}>
          <Users /> Crear y unirme
        </button>
      </div>
    </Dialog>
  );
}
