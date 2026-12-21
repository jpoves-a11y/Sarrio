import { useEffect, useMemo, useState, useSyncExternalStore } from "react";
import { Link, useLocation, useNavigate, useParams, useSearchParams } from "react-router";
import { ArrowLeft, Check, Crosshair, Flag, Maximize2, MountainSnow, Redo2, Route as RouteIcon, Save, Signpost, Trash2, TriangleAlert, Undo2, X } from "lucide-react";
import { api } from "../api/api";
import type { PeakRef } from "../api/types";
import { isSearchShortcut, PeakSearch } from "../app/PeakSearch";
import { BreakdownBar } from "../design/BreakdownBar";
import { Dialog, ErrorBox, SectionHeader, Segmented, Spinner, StatRow } from "../design/components";
import { ElevationProfile } from "../design/ElevationProfile";
import { DesignerMap } from "../designer/DesignerMap";
import { DesignerModel, summitWaypoint, type ColorMode, type Status } from "../designer/model";
import { routeDuration, warningTitle } from "../kit/trails/analysis";
import { placeTitle, isPaid, placeCapacity, isRestrictedPlace } from "../kit/trails/data";
import { ENDING_TITLES, type Ending } from "../kit/trails/design";
import { DIFFICULTIES, PLACE_KINDS, SURFACES, WAY_KINDS, routeDistance } from "../kit/trails/labels";
import { SLOPE_COLORS } from "../kit/slope";
import { SPORT_TITLES } from "../kit/sport";
import type { SportType, TrackPoint } from "../kit/types";
import { fmtInt, fmtKm, fmtMeters } from "../lib/format";

/**
 * El diseñador de rutas (como `Features/Designer` en la app): rutas a pie por los senderos de
 * OpenStreetMap, editables, que se guardan con nombre como ruta por hacer. Empieza por el destino:
 * adónde → rutas sugeridas → salida a mano → editor.
 */
export function DesignerPage() {
  const { routeId } = useParams();
  const [params] = useSearchParams();
  const location = useLocation();
  const [model, setModel] = useState<DesignerModel | null>(null);

  // La cima de partida: del estado de la navegación (ficha del pico, Globo) o de `?pico=`
  const statePeak = (location.state as { peak?: PeakRef } | null)?.peak ?? null;
  const peakParam = Number(params.get("pico")) || null;
  const center = useMemo<[number, number]>(() => {
    if (statePeak) return [statePeak.lon, statePeak.lat];
    const lat = Number(params.get("lat")), lon = Number(params.get("lon"));
    return Number.isFinite(lat) && Number.isFinite(lon) && (lat || lon) ? [lon, lat] : [0.35, 42.62];
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  // Un modelo (y su Web Worker) por ruta: se crea aquí y se cierra al salir
  useEffect(() => {
    const m = new DesignerModel();
    let cancelled = false;
    setModel(m);
    (async () => {
      const peak = statePeak ?? (peakParam ? await api.peak(peakParam).catch(() => null) : null);
      if (cancelled) return;
      await m.start({ peak, routeId: routeId ?? null, center: { lat: center[1], lon: center[0] } });
    })();
    return () => {
      cancelled = true;
      m.dispose();
    };
  }, [routeId]); // eslint-disable-line react-hooks/exhaustive-deps

  if (!model) return <div className="page wide designer-page" />;
  return <DesignerView key={model.id} model={model} center={center} />;
}

function DesignerView({ model, center }: { model: DesignerModel; center: [number, number] }) {
  useSyncExternalStore(model.subscribe, () => model.version);
  const [hover, setHover] = useState<TrackPoint | null>(null);

  // Deshacer y rehacer con el teclado
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey) || e.key.toLowerCase() !== "z") return;
      if ((e.target as HTMLElement).closest("input, textarea")) return;
      e.preventDefault();
      if (e.shiftKey) model.redo();
      else model.undo();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [model]);

  return (
    <div className="page wide designer-page">
      <DesignerMap model={model} center={center} hover={hover} />
      <aside className="designer-panel card floating">
        {model.stage === "destination" && <DestinationPanel model={model} />}
        {model.stage === "suggestions" && <SuggestionsPanel model={model} />}
        {model.stage === "manual" && <ManualPanel model={model} />}
        {model.stage === "editing" && <EditorPanel model={model} onHover={setHover} />}
      </aside>
      <StatusCard status={model.status} onRetry={() => model.retry()} />
      {model.selectedPlace && <PlaceCard model={model} />}
    </div>
  );
}

// MARK: Pasos

function DestinationPanel({ model }: { model: DesignerModel }) {
  const top = model.mapPeaks.slice(0, 8);
  // ⌘K / Ctrl K enfoca este buscador (fuera del diseñador lleva al del Globo)
  const [focusKey, setFocusKey] = useState<number | undefined>(undefined);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => isSearchShortcut(e) && setFocusKey(Date.now());
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);
  return (
    <div className="designer-step">
      <CloseLink />
      <div className="eyebrow accent">Diseñar una ruta</div>
      <h2>¿Adónde quieres ir?</h2>
      <p className="muted small">Busca una cima, elige una de la zona o haz clic en cualquier punto del mapa.</p>
      <PeakSearch onPick={(p) => model.chooseDestination(summitWaypoint(p))} focusKey={focusKey} />
      {top.length > 0 && (
        <>
          <SectionHeader title="Cimas de la zona" />
          <div className="list compact">
            {top.map((p) => (
              <button key={p.id} className="row-item link" onClick={() => model.tapPeak(p)}>
                <MountainSnow size={18} strokeWidth={1.4} className="accent" />
                <span className="grow title">{p.nameEs ?? p.name}</span>
                <span className="num muted">{p.ele != null ? `${fmtMeters(p.ele)} m` : ""}</span>
              </button>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

function SuggestionsPanel({ model }: { model: DesignerModel }) {
  const d = model.destination!;
  return (
    <div className="designer-step">
      <button className="btn ghost small back" onClick={() => model.back()}>
        <ArrowLeft size={16} /> Otro destino
      </button>
      <div className="eyebrow accent">Rutas hasta</div>
      <h2>
        {d.name ?? "El punto elegido"}
        {d.ele != null && <span className="num muted"> {fmtMeters(d.ele)} m</span>}
      </h2>
      {model.findingApproaches ? (
        <div className="finding">
          <Spinner /> <span className="muted">Buscando rutas desde los aparcamientos y las salidas de la zona…</span>
        </div>
      ) : model.approaches.length === 0 ? (
        <p className="muted small">No hay aparcamientos ni inicios de sendero con camino hasta aquí. Elige tú la salida.</p>
      ) : (
        <div className="approaches">
          {model.approaches.map((a, i) => (
            <button key={a.id} className={`approach-card ${i === model.selectedApproach ? "on" : ""}`} onClick={() => model.selectApproach(i)} onDoubleClick={() => model.useApproach(i)}>
              <div className="approach-head">
                <b>Desde {placeTitle(a.place)}</b>
                {isPaid(a.place) && <span className="chip">De pago</span>}
              </div>
              <div className="approach-figures num">
                <span>
                  <b>{routeDuration(a.duration)}</b> ida y vuelta
                </span>
                <span>{fmtKm(a.distance)} km</span>
                <span>{fmtInt(a.gain)} m+</span>
                {a.hardest != null && <span className="chip" style={{ background: DIFFICULTIES[a.hardest]!.color, color: "#fff" }}>{DIFFICULTIES[a.hardest]!.code}</span>}
              </div>
              {a.marked.length > 0 && (
                <div className="meta muted">
                  <Signpost size={13} /> {a.marked.join(" · ")}
                </div>
              )}
            </button>
          ))}
        </div>
      )}
      <div className="designer-actions">
        {model.approaches.length > 0 && (
          <button className="btn primary" onClick={() => model.useApproach(model.selectedApproach)}>
            <Check size={16} /> Usar esta ruta
          </button>
        )}
        <button className="btn secondary" onClick={() => model.chooseStartMyself()} disabled={model.findingApproaches && !model.overlay}>
          <Crosshair size={16} /> Elegir yo la salida
        </button>
      </div>
    </div>
  );
}

function ManualPanel({ model }: { model: DesignerModel }) {
  const a = model.analysis;
  const start = model.manualStart, end = model.manualEnd;
  return (
    <div className="designer-step">
      <button className="btn ghost small back" onClick={() => model.back()}>
        <ArrowLeft size={16} /> Rutas sugeridas
      </button>
      <div className="eyebrow accent">Hasta {model.destination?.name ?? "el punto elegido"}</div>
      <h2>¿Desde dónde sales?</h2>
      <label className="switch-row">
        <input type="checkbox" checked={model.sameStartAndEnd} onChange={(e) => model.setSameStartAndEnd(e.target.checked)} />
        <span>Misma salida que llegada</span>
      </label>
      {model.sameStartAndEnd ? (
        <Segmented<Ending>
          value={model.design.ending}
          onChange={(v) => model.setManualEnding(v)}
          options={[
            { value: "sameWay", label: ENDING_TITLES.sameWay },
            { value: "otherWay", label: ENDING_TITLES.otherWay },
          ]}
        />
      ) : (
        <StartEndControls model={model} />
      )}
      <div className="manual-points">
        <div>
          <span className="muted">Salida</span> <b>{start ? (start.name ?? "Punto del mapa") : "Haz clic en una P del mapa o en cualquier punto"}</b>
        </div>
        {!model.sameStartAndEnd && (
          <div>
            <span className="muted">Llegada</span> <b>{end ? (end.name ?? "Punto del mapa") : model.hasStart ? "Haz clic donde acabas" : "—"}</b>
          </div>
        )}
      </div>
      {a && <Figures model={model} />}
      <div className="designer-actions">
        <button className="btn primary" disabled={!model.manualReady} onClick={() => model.finishManual()}>
          <Check size={16} /> Usar esta ruta
        </button>
      </div>
    </div>
  );
}

function StartEndControls({ model }: { model: DesignerModel }) {
  return (
    <div className="start-end">
      <button className={`btn small ${model.isMarking("start") ? "primary" : "secondary"}`} onClick={() => model.mark("start")}>
        <Crosshair size={14} /> Marcar la salida
      </button>
      <button className={`btn small ${model.isMarking("end") ? "primary" : "secondary"}`} onClick={() => model.mark("end")}>
        <Flag size={14} /> Marcar la llegada
      </button>
    </div>
  );
}

function Figures({ model }: { model: DesignerModel }) {
  const a = model.analysis;
  return (
    <div className={`designer-figures num ${model.computing ? "computing" : ""}`}>
      <div>
        <b>{a ? fmtKm(a.distance) : "—"}</b>
        <span>km</span>
      </div>
      <div>
        <b>{a ? fmtInt(a.gain) : "—"}</b>
        <span>m+</span>
      </div>
      <div>
        <b>{a ? routeDuration(a.duration) : "—"}</b>
        <span>MIDE</span>
      </div>
    </div>
  );
}

function EditorPanel({ model, onHover }: { model: DesignerModel; onHover: (p: TrackPoint | null) => void }) {
  const navigate = useNavigate();
  const a = model.analysis;
  const r = model.result;
  const [saving, setSaving] = useState(false);
  const [tab, setTab] = useState<"route" | "options">("route");
  const ws = model.design.waypoints;
  const summits = r && a ? ws.flatMap((w, k) => (w.kind === "summit" && r.waypointIndices[k] != null ? [{ index: nearestTrackIndex(a.track, w), name: w.name ?? "" }] : [])) : [];
  const faster = model.fasterStart;

  return (
    <div className="designer-step editor">
      <div className="editor-top">
        <Link to={model.editing ? `/ruta/${model.editing.id}` : "/cumbres?ver=por-hacer"} className="btn ghost small back">
          <ArrowLeft size={16} /> {model.editing ? "La ruta" : "Salir"}
        </Link>
        <div className="toolbar">
          <button className="icon-btn" title="Deshacer (Ctrl Z)" disabled={!model.canUndo} onClick={() => model.undo()}>
            <Undo2 size={16} />
          </button>
          <button className="icon-btn" title="Rehacer (Ctrl Mayús Z)" disabled={!model.canRedo} onClick={() => model.redo()}>
            <Redo2 size={16} />
          </button>
          <button className="icon-btn" title="Encuadrar la ruta" onClick={() => model.refit()}>
            <Maximize2 size={16} />
          </button>
        </div>
      </div>
      <h2>{model.editing?.title ?? (model.destination?.name ? `Hasta ${model.destination.name}` : "Tu ruta")}</h2>
      <Figures model={model} />
      {!model.hasStart && <p className="hint">Haz clic en el mapa para poner la salida.</p>}
      {model.hasStart && ws.length < 2 && <p className="hint">Haz clic en el mapa o en una cima para añadir puntos.</p>}

      <Segmented
        value={tab}
        onChange={setTab}
        options={[
          { value: "route", label: "Ruta" },
          { value: "options", label: "Opciones" },
        ]}
      />

      {tab === "route" ? (
        <>
          {a && a.warnings.length > 0 && (
            <ul className="warnings">
              {a.warnings.map((w) => (
                <li key={warningTitle(w)}>
                  <TriangleAlert size={15} className="accent" /> {warningTitle(w)}
                </li>
              ))}
            </ul>
          )}

          {(faster || (r && (r.alternatives.length > 0 || r.nearbyPeaks.length > 0)) || model.markedRoutes.length > 0) && (
            <div className="ideas">
              {faster && (
                <button className="idea" onClick={() => model.useStart(faster.start)}>
                  <b>Salir desde {placeTitle(faster.start.place)}</b>
                  <span>{routeDuration(faster.saving)} menos hasta la cima</span>
                </button>
              )}
              {r?.alternatives.map((alt) => (
                <button key={alt.kind} className="idea" onClick={() => model.useAlternative(alt)}>
                  <b>{alt.kind === "otherWayBack" ? "Volver por otro camino" : "Sin pasar por caminos privados"}</b>
                  <span>{alt.extra >= 0 ? `${routeDistance(alt.extra)} más` : `${routeDistance(-alt.extra)} menos`}</span>
                </button>
              ))}
              {r?.nearbyPeaks.map((n) => (
                <button key={n.peak.id} className="idea" onClick={() => model.useNearbyPeak(n)}>
                  <b>Subir también {n.peak.nameEs ?? n.peak.name}</b>
                  <span>
                    {n.peak.ele != null ? `${fmtMeters(n.peak.ele)} m · ` : ""}a {routeDistance(n.distance)} de la ruta
                  </span>
                </button>
              ))}
              {model.markedRoutes.slice(0, 2).map((m) => (
                <button key={m.route.id} className="idea" onClick={() => model.follow(m)}>
                  <b>Seguir {m.route.ref ?? m.route.name ?? "la ruta señalizada"}</b>
                  <span>{routeDistance(m.length)} señalizados</span>
                </button>
              ))}
            </div>
          )}

          <SectionHeader title="Puntos" trailing={<span className="muted small">Arrástralos en el mapa · clic derecho para quitar</span>} />
          <ol className="waypoints">
            {ws.map((w, i) => (
              <li key={w.id}>
                <span className="wp-dot" data-kind={w.kind}>
                  {w.kind === "summit" ? "▲" : i === 0 && model.hasStart ? (w.kind === "parking" ? "P" : "S") : i}
                </span>
                <span className="grow">
                  <b>{w.name ?? (i === 0 && model.hasStart ? "Salida" : `Punto ${i}`)}</b>
                  {a && a.waypointTimes[i] != null && i > 0 && <span className="muted num"> · {routeDuration(a.waypointTimes[i]!)}</span>}
                </span>
                {i > 0 && (
                  <button className="link-btn" title="Cómo se llega aquí" onClick={() => model.toggleMode(w.id)}>
                    {w.mode === "trails" ? "por senderos" : "en recto"}
                  </button>
                )}
                <button className="icon-btn" title="Quitar" onClick={() => model.remove(w.id)}>
                  <X size={14} />
                </button>
              </li>
            ))}
          </ol>

          {a && a.track.some((p) => p.ele != null) && (
            <>
              <SectionHeader
                title="Perfil"
                trailing={
                  <Segmented<ColorMode>
                    value={model.colorMode}
                    onChange={(v) => model.setColorMode(v)}
                    options={[
                      { value: "slope", label: "Pendiente" },
                      { value: "surface", label: "Superficie" },
                      { value: "kind", label: "Camino" },
                    ]}
                  />
                }
              />
              <ElevationProfile points={a.track} summits={summits} height={130} onHover={(i) => onHover(i == null ? null : (a.track[i] ?? null))} />
            </>
          )}

          {a && r && (
            <>
              <SectionHeader title="Terreno" />
              <BreakdownBar title="Tipo de camino" items={a.kinds.map((k) => ({ label: WAY_KINDS[k.key].title, meters: k.meters, color: WAY_KINDS[k.key].color }))} />
              <BreakdownBar title="Superficie" items={a.surfaces.map((k) => ({ label: SURFACES[k.key].title, meters: k.meters, color: SURFACES[k.key].color }))} />
              <BreakdownBar
                title="Dificultad"
                sorted={false}
                items={a.difficulties.map((d) => (d.key != null ? { label: `${DIFFICULTIES[d.key]!.code} · ${DIFFICULTIES[d.key]!.title}`, meters: d.meters, color: DIFFICULTIES[d.key]!.color } : { label: "Sin dato", meters: d.meters, color: "#c7c7cc" }))}
              />
              <BreakdownBar
                title="Pendiente"
                sorted={false}
                items={[
                  { label: "Menos del 5 %", meters: a.slopes.flat, color: SLOPE_COLORS[0] },
                  { label: "5-10 %", meters: a.slopes.easy, color: SLOPE_COLORS[1] },
                  { label: "10-20 %", meters: a.slopes.moderate, color: SLOPE_COLORS[2] },
                  { label: "20-30 %", meters: a.slopes.hard, color: SLOPE_COLORS[3] },
                  { label: "Más del 30 %", meters: a.slopes.veryHard, color: SLOPE_COLORS[4] },
                ]}
              />
              {a.places.length > 0 && (
                <>
                  <SectionHeader title="En el camino" />
                  <div className="list compact">
                    {a.places.slice(0, 12).map((p) => (
                      <div key={p.place.id} className="row-item">
                        <span className="grow">{p.place.name ? `${p.place.name} · ${PLACE_KINDS[p.place.kind].toLowerCase()}` : PLACE_KINDS[p.place.kind]}</span>
                        <span className="num muted">km {(p.along / 1000).toFixed(1).replace(".", ",")}</span>
                      </div>
                    ))}
                  </div>
                </>
              )}
            </>
          )}
        </>
      ) : (
        <OptionsPanel model={model} />
      )}

      <div className="designer-actions sticky">
        <button className="btn primary" disabled={!a || model.computing} onClick={() => setSaving(true)}>
          <Save size={16} /> {model.editing ? "Guardar los cambios" : "Guardar la ruta"}
        </button>
        <button className="btn ghost" onClick={() => model.changeDestination()}>
          <Trash2 size={15} /> Empezar de nuevo
        </button>
      </div>
      {saving && <SaveDialog model={model} onClose={() => setSaving(false)} onSaved={(id) => navigate(`/ruta/${id}`)} />}
    </div>
  );
}

function nearestTrackIndex(track: TrackPoint[], p: { lat: number; lon: number }): number {
  let best = 0, bestD = Infinity;
  track.forEach((t, i) => {
    const d = (t.lat - p.lat) ** 2 + (t.lon - p.lon) ** 2;
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  });
  return best;
}

/** Cómo se vuelve y cómo se traza (`RouteProfile`). */
function OptionsPanel({ model }: { model: DesignerModel }) {
  const p = model.design.profile;
  return (
    <div className="options">
      <div className="field">
        <label>Vuelta</label>
        <Segmented<Ending>
          value={model.design.ending}
          onChange={(v) => model.setEnding(v)}
          options={(["sameWay", "otherWay", "none"] as Ending[]).map((e) => ({ value: e, label: ENDING_TITLES[e] }))}
        />
      </div>
      {!model.sameStartAndEnd && <StartEndControls model={model} />}
      <div className="field">
        <label>Lo más difícil que aceptas</label>
        <div className="difficulty-pick">
          {[1, 2, 3, 4, 5, 6].map((d) => (
            <button key={d} className={p.maxDifficulty === d ? "on" : ""} style={{ ["--c" as string]: DIFFICULTIES[d]!.color }} onClick={() => model.setProfile((x) => (x.maxDifficulty = d as 1 | 2 | 3 | 4 | 5 | 6))} title={DIFFICULTIES[d]!.title}>
              {DIFFICULTIES[d]!.code}
            </button>
          ))}
        </div>
        <p className="muted small">{DIFFICULTIES[p.maxDifficulty]!.title}</p>
      </div>
      <label className="switch-row">
        <input type="checkbox" checked={p.avoidRoads} onChange={(e) => model.setProfile((x) => (x.avoidRoads = e.target.checked))} />
        <span>Evitar carreteras</span>
      </label>
      <label className="switch-row">
        <input type="checkbox" checked={p.preferMarked} onChange={(e) => model.setProfile((x) => (x.preferMarked = e.target.checked))} />
        <span>Preferir rutas señalizadas (GR, PR, SL)</span>
      </label>
      <label className="switch-row">
        <input type="checkbox" checked={p.avoidPrivate} onChange={(e) => model.setProfile((x) => (x.avoidPrivate = e.target.checked))} />
        <span>Evitar caminos privados</span>
      </label>
      <p className="muted small">Por defecto se pasa por los caminos privados si es lo más corto, en rojo y con aviso.</p>
    </div>
  );
}

const SAVE_SPORTS: SportType[] = ["hiking", "trail_running", "mountaineering", "snowshoeing", "backcountry_skiing"];

function SaveDialog({ model, onClose, onSaved }: { model: DesignerModel; onClose: () => void; onSaved: (id: string) => void }) {
  const suggested = model.editing?.title ?? (model.destination?.name ? `${model.destination.name}${model.design.waypoints[0]?.name ? ` desde ${model.design.waypoints[0].name.replace(/^Aparcamiento /, "")}` : ""}` : "");
  const [name, setName] = useState(suggested);
  const [sport, setSport] = useState<SportType>((model.editing?.sportType as SportType) ?? "hiking");
  const [error, setError] = useState<Error | null>(null);
  const [busy, setBusy] = useState(false);
  return (
    <Dialog title={model.editing ? "Guardar los cambios" : "Guardar la ruta"} onClose={onClose}>
      <form
        style={{ display: "flex", flexDirection: "column", gap: 16 }}
        onSubmit={async (e) => {
          e.preventDefault();
          setBusy(true);
          try {
            const saved = await model.save(name, sport);
            onSaved(saved.id);
          } catch (err) {
            setError(err as Error);
          } finally {
            setBusy(false);
          }
        }}
      >
        <div className="field">
          <label htmlFor="route-name">Nombre</label>
          <input id="route-name" className="input" maxLength={120} autoFocus value={name} onChange={(e) => setName(e.target.value)} />
        </div>
        <div className="field">
          <label htmlFor="route-sport">Actividad</label>
          <select id="route-sport" className="input" value={sport} onChange={(e) => setSport(e.target.value as SportType)}>
            {SAVE_SPORTS.map((s) => (
              <option key={s} value={s}>
                {SPORT_TITLES[s]}
              </option>
            ))}
          </select>
        </div>
        {model.analysis && (
          <StatRow
            stats={[
              { label: "Distancia", value: fmtKm(model.analysis.distance), unit: "km" },
              { label: "Desnivel", value: fmtInt(model.analysis.gain), unit: "m" },
              { label: "Tiempo", value: routeDuration(model.analysis.duration) },
            ]}
          />
        )}
        <p className="muted small">Se guarda en Por hacer, en la web y en el iPhone. Solo la ves tú.</p>
        {error && <ErrorBox error={error} />}
        <div className="actions">
          <button type="button" className="btn secondary" onClick={onClose}>
            Cancelar
          </button>
          <button className="btn primary" disabled={busy}>
            {busy ? "Guardando…" : "Guardar"}
          </button>
        </div>
      </form>
    </Dialog>
  );
}

function CloseLink() {
  return (
    <Link to="/cumbres?ver=por-hacer" className="btn ghost small back">
      <ArrowLeft size={16} /> Salir
    </Link>
  );
}

// MARK: Carga y sitios

/** Cómo va la carga de la zona (como `DesignerLoadingCard`): la espera, los reintentos, los MB y el relieve. */
function StatusCard({ status, onRetry }: { status: Status; onRetry: () => void }) {
  const [, tick] = useState(0);
  useEffect(() => {
    if (status.kind !== "loading") return;
    const t = setInterval(() => tick((n) => n + 1), 500);
    return () => clearInterval(t);
  }, [status.kind]);
  if (status.kind === "idle") return null;
  if (status.kind === "failed") {
    return (
      <div className="designer-status card floating">
        <TriangleAlert size={18} className="accent" />
        <div className="grow">
          <b>No se pudo cargar la zona</b>
          <p className="muted small">{status.message}</p>
        </div>
        <button className="btn secondary small" onClick={onRetry}>
          Reintentar
        </button>
      </div>
    );
  }
  const p = status.phase;
  const now = Date.now();
  const mb = (bytes: number) => {
    const v = bytes / 1_000_000;
    return v >= 10 ? String(Math.round(v)) : Math.max(v, bytes > 0 ? 0.1 : 0).toFixed(1).replace(".", ",");
  };
  let title = "Preparando la zona", figure: string | null = null, fraction: number | null = null, detail: string | null = null;
  if (p.phase === "trails") {
    const t = p.progress;
    if (t.state === "waiting") {
      title = "Pidiendo los senderos a OpenStreetMap";
      figure = `${Math.max(0, Math.floor((now - t.since) / 1000))} s`;
    } else if (t.state === "retrying") {
      title = "OpenStreetMap está saturado";
      figure = `otra vez en ${Math.max(0, Math.ceil((t.at - now) / 1000))} s`;
      detail = `Intento ${t.attempt}.`;
    } else {
      title = "Descargando los senderos";
      figure = t.expected ? `${mb(t.received)} de ${mb(Math.max(t.expected, t.received))} MB` : `${mb(t.received)} MB`;
      fraction = t.expected ? t.received / Math.max(t.expected, t.received, 1) : null;
    }
  } else if (p.phase === "relief") {
    title = "Leyendo el relieve";
    if (p.total > 0) {
      figure = `${p.done} de ${p.total}`;
      fraction = p.done / p.total;
    }
  } else if (p.phase === "network") title = "Preparando la red de senderos";
  return (
    <div className="designer-status card floating" role="status">
      <Spinner />
      <div className="grow">
        <div className="status-line">
          <b>{title}</b>
          {figure && <span className="num muted">{figure}</span>}
        </div>
        <div className="status-bar">{fraction != null ? <span style={{ width: `${Math.min(100, fraction * 100)}%` }} /> : <span className="indeterminate" />}</div>
        {detail && <p className="muted small">{detail}</p>}
      </div>
    </div>
  );
}

/** Un sitio del mapa (aparcamiento, fuente, refugio…): qué es y usarlo en la ruta. */
function PlaceCard({ model }: { model: DesignerModel }) {
  const place = model.selectedPlace!;
  const start = place.kind === "parking" || place.kind === "trailhead";
  const cap = placeCapacity(place);
  return (
    <div className="place-card card floating">
      <button className="icon-btn close" onClick={() => model.closePlace()} aria-label="Cerrar">
        <X size={16} />
      </button>
      <div className="eyebrow accent">{PLACE_KINDS[place.kind]}</div>
      <b>{placeTitle(place)}</b>
      <p className="muted small">{[isPaid(place) ? "De pago" : null, isRestrictedPlace(place) ? "Privado o solo clientes" : null, cap ? `${cap} plazas` : null].filter(Boolean).join(" · ")}</p>
      <button className="btn primary small" onClick={() => model.usePlace(place)}>
        <RouteIcon size={14} /> {start ? "Salir desde aquí" : "Pasar por aquí"}
      </button>
    </div>
  );
}
