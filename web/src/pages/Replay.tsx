import { useEffect, useMemo, useRef, useState } from "react";
import { useNavigate, useParams, useSearchParams } from "react-router";
import { ArrowLeft, Pause, Play, RotateCcw, Share2 } from "lucide-react";
import { api } from "../api/api";
import type { ActivityDetail, PlannedRouteDetail } from "../api/types";
import { ErrorBox, Loading, Segmented } from "../design/components";
import { ReplayDirector, type ReplayTimeline } from "../kit/replay/director";
import { sportTitle } from "../kit/sport";
import { fmtDate, fmtDuration } from "../lib/format";
import { mide, routeEstimate, timed } from "../kit/routeEstimate";
import { defaultDeparture, plannedPoints } from "../lib/planned";
import { segmentsFrom } from "../lib/track";
import { useAsync } from "../lib/useAsync";
import { isStandard } from "../map/mapLook";
import { mapLook } from "../map/mapLook";
import { TerrainMap } from "../map/TerrainMap";
import { AheadLoader, FrameWatch, preloadViews, untilReady } from "../map/preload";
import { setPrefetchPaused } from "../map/prefetch";
import { cameraOptions, ReplayScene, replayStats } from "../replay/scene";
import { ShareVideoDialog, type FlightSource } from "../replay/ShareVideo";

/** El vuelo 3D de una salida (como `ActivityReplayView`). */
export function ReplayPage() {
  const { id = "" } = useParams();
  const detail = useAsync(() => api.activity(id), [id]);
  const source = useMemo(() => (detail.data ? activitySource(detail.data) : null), [detail.data]);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  return <ReplayView source={source!} />;
}

/** El vuelo de una ruta por hacer: para verla antes de ir. */
export function PlannedReplayPage() {
  const { id = "" } = useParams();
  const [params] = useSearchParams();
  const departure = Number(params.get("salida")) || defaultDeparture();
  const detail = useAsync(() => api.plannedRoute(id), [id]);
  const source = useMemo(() => (detail.data ? plannedSource(detail.data, departure) : null), [detail.data, departure]);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  return <ReplayView source={source!} />;
}

function activitySource(d: ActivityDetail): FlightSource {
  return {
    title: d.activity.title ?? sportTitle(d.activity.sportType),
    date: fmtDate(d.activity.startAt),
    track: segmentsFrom(d.track, d.activity.startAt).flat(),
    peaks: d.ascents.map((a) => a.peak),
    startAt: d.activity.startAt,
    durationS: d.activity.durationS,
    cacheKey: `act:${d.activity.id}:${d.track.reduce((n, seg) => n + seg.length, 0)}`,
  };
}

/** Con las horas MIDE desde la salida elegida: la luz del vuelo es la de ese día a esa hora. */
function plannedSource(d: PlannedRouteDetail, departure: number): FlightSource {
  const points = plannedPoints(d);
  const e = routeEstimate(points);
  const duration = mide(d.route.distanceM ?? e.distance, d.route.elevGainM ?? e.elevationGain, d.route.elevLossM ?? e.elevationLoss);
  return {
    title: d.route.title ?? "Ruta por hacer",
    date: `Por hacer · unas ${fmtDuration(duration)}`,
    track: timed(points, departure),
    peaks: d.route.peaks,
    startAt: departure,
    durationS: duration,
    cacheKey: `route:${d.route.id}:${d.route.updatedAt ?? d.route.createdAt}:${departure}`,
  };
}

type Speed = "0.6" | "1" | "1.5";

function ReplayView({ source }: { source: FlightSource }) {
  const navigate = useNavigate();
  const { track, peaks } = source;

  const scene = useRef<ReplayScene | null>(null);
  const timeline = useRef<ReplayTimeline | null>(null);
  const director = useRef<ReplayDirector | null>(null);
  const elapsed = useRef(0);
  const playing = useRef(false);
  const raf = useRef(0);
  const generation = useRef(0);
  const mapRef = useRef<mapboxgl.Map | null>(null);
  const watch = useRef<FrameWatch | null>(null);
  // Carga por delante (5 s) lo que va a salir, de tanda en tanda
  const ahead = useRef<AheadLoader | null>(null);
  const holdMs = useRef(0);
  const [holding, setHolding] = useState(false);

  const [phase, setPhase] = useState<"loading" | "ready" | "error">("loading");
  const [preload, setPreload] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);
  const [progress, setProgress] = useState(0);
  const [stats, setStats] = useState<ReturnType<typeof replayStats> | null>(null);
  const [speed, setSpeed] = useState<Speed>("1");
  const [error, setError] = useState<string | null>(null);
  const [sharing, setSharing] = useState(false);

  const stop = () => {
    playing.current = false;
    cancelAnimationFrame(raf.current);
    setIsPlaying(false);
  };

  const showFrame = (frameStats: ReturnType<typeof replayStats>, t: number, end: number) => {
    setStats((prev) => (prev && prev.km === frameStats.km && prev.ele === frameStats.ele && prev.gain === frameStats.gain ? prev : frameStats));
    setProgress(t / end);
  };

  /** Lo de los próximos segundos del vuelo, a la memoria del mapa. */
  const preloadAhead = (t: number) => ahead.current?.tick(t);

  /** ¿Está cargado lo que se ve? (sin las capas del vuelo, que cambian en cada fotograma) */
  const mapReady = () => {
    try {
      // El satélite y el relieve (lo que se vería sin cargar); las etiquetas y carreteras, no
      return watch.current?.ready({ live: true, types: ["raster", "raster-dem", "raster-array"] }) ?? true;
    } catch {
      // La red falla una y otra vez: se sigue, no se queda parado para siempre
      return true;
    }
  };

  const play = () => {
    const d = director.current, s = scene.current;
    if (!d || !s) return;
    if (elapsed.current >= d.end) restart();
    playing.current = true;
    setIsPlaying(true);
    let last = performance.now();
    const tick = (now: number) => {
      if (!playing.current || !director.current) return;
      const dt = Math.min(0.05, (now - last) / 1000);
      last = now;
      // Si lo que se ve aún no ha cargado, el vuelo espera (como un vídeo que carga) en vez de enseñar
      // zonas sin cargar
      if (!mapReady()) {
        holdMs.current += dt * 1000;
        // Un respiro antes de parar (lo de la memoria suele llegar al momento); después, se espera
        if (holdMs.current > 120) {
          if (holdMs.current > 400) setHolding(true);
          raf.current = requestAnimationFrame(tick);
          return;
        }
      } else if (holdMs.current) {
        holdMs.current = 0;
        setHolding(false);
      }
      elapsed.current += dt;
      preloadAhead(elapsed.current);
      const frame = director.current.frame(elapsed.current, dt);
      s.apply(frame);
      showFrame(replayStats(s.plan, frame.trail), elapsed.current, director.current.end);
      if (frame.isOver) {
        stop();
        return;
      }
      raf.current = requestAnimationFrame(tick);
    };
    raf.current = requestAnimationFrame(tick);
  };

  const restart = (newSpeed = speed) => {
    const s = scene.current;
    if (!s) return;
    timeline.current = s.timeline(Number(newSpeed));
    director.current = new ReplayDirector(timeline.current);
    const map = mapRef.current;
    if (map) {
      const views = ReplayDirector.cameraSchedule(timeline.current, { every: 0.25 }).map((c) => ({ t: c.t, view: cameraOptions(map, c.camera) }));
      ahead.current = new AheadLoader(map, views, 5, { chunk: 6 });
    }
    elapsed.current = 0;
    const frame = director.current.frame(0, 0);
    s.apply(frame);
    showFrame(replayStats(s.plan, 0), 0, director.current.end);
  };

  const seek = (fraction: number) => {
    const s = scene.current, tl = timeline.current;
    if (!s || !tl) return;
    stop();
    const end = new ReplayDirector(tl).end;
    const { director: d, frame } = ReplayScene.directorAt(tl, fraction * end);
    director.current = d;
    elapsed.current = fraction * end;
    ahead.current?.reset(elapsed.current);
    preloadAhead(elapsed.current);
    s.apply(frame);
    showFrame(replayStats(s.plan, frame.trail), elapsed.current, end);
  };

  // Mientras se ve el vuelo, nada se precarga en segundo plano (la red, para el vuelo)
  useEffect(() => {
    setPrefetchPaused(true);
    return () => {
      stop();
      watch.current?.dispose();
      setPrefetchPaused(false);
    };
  }, []);

  const ready = async (map: mapboxgl.Map) => {
    const run = ++generation.current;
    const cancelled = () => run !== generation.current;
    stop();
    setPhase("loading");
    setPreload(0);
    try {
      mapRef.current = map;
      watch.current?.dispose();
      watch.current = new FrameWatch(map);
      // Para medir (pruebas): qué falta por cargar
      (globalThis as { __sarrioFlightWatch?: FrameWatch }).__sarrioFlightWatch = watch.current;
      const s = new ReplayScene(map, track, peaks, source.startAt, source.durationS, isStandard(mapLook.get().kind));
      s.setup();
      scene.current = s;
      restart();
      // Precarga del arranque (como la app): el vuelo y los primeros segundos de marcha, en paralelo y
      // en la memoria del mapa
      const start = ReplayDirector.startCameras(timeline.current!).map((c) => cameraOptions(map, c));
      await preloadViews(map, start, { onProgress: (f) => setPreload(f * 0.9), isCancelled: cancelled, keep: true, chunk: 6, concurrency: 3 });
      if (cancelled()) return;
      restart();
      // Y no empieza hasta que lo primero que se ve está cargado del todo
      await untilReady(map, watch.current, { isCancelled: cancelled });
      if (cancelled()) return;
      setPreload(1);
      setPhase("ready");
      preloadAhead(0);
      play();
    } catch (e) {
      if ((e as Error).name === "AbortError" || cancelled()) return;
      setError((e as Error).message);
      setPhase("error");
    }
  };

  return (
    <div className="page wide replay-page">
      <TerrainMap lookControl interactive={false} look={{ places: false, exaggeration: 1.4 }} style={{ position: "absolute", inset: 0, height: "100%" }} onReady={(map) => void ready(map)} />
      <div className="replay-shade" />
      <header className="replay-top">
        <button className="btn ghost small replay-back" onClick={() => navigate(-1)}>
          <ArrowLeft size={16} /> Volver
        </button>
        <div className="replay-title">
          <b>{source.title}</b>
          <span>{source.date}</span>
        </div>
        {stats && (
          <div className="replay-stats num">
            <div>
              <b>{stats.km}</b>
              <span>KM</span>
            </div>
            {stats.ele && (
              <div>
                <b>{stats.ele}</b>
                <span>ALTITUD</span>
              </div>
            )}
            {stats.gain && (
              <div>
                <b>{stats.gain}</b>
                <span>DESNIVEL</span>
              </div>
            )}
          </div>
        )}
      </header>

      {phase === "loading" && (
        <div className="replay-loading card floating appear">
          <img src="/brand/sarrio-mark.svg" alt="" width={34} height={39} />
          <div>
            <b>Preparando el vuelo…</b>
            <div className="progress">
              <div className="bar" style={{ width: `${Math.max(4, preload * 100)}%` }} />
            </div>
          </div>
        </div>
      )}
      {phase === "error" && error && (
        <div className="replay-loading card floating">
          <ErrorBox error={new Error(error)} />
        </div>
      )}

      {phase === "ready" && holding && (
        <div className="replay-buffering card floating" role="status">
          <span className="spinner" /> Cargando el mapa…
        </div>
      )}
      {phase === "ready" && (
        <footer className="replay-controls card floating appear">
          <button className="btn primary small" onClick={() => (isPlaying ? stop() : play())} aria-label={isPlaying ? "Pausa" : "Reproducir"}>
            {isPlaying ? <Pause size={16} /> : <Play size={16} />}
          </button>
          <button
            className="btn secondary small"
            onClick={() => {
              stop();
              restart();
              play();
            }}
            aria-label="Repetir"
          >
            <RotateCcw size={16} />
          </button>
          <input
            className="replay-scrub"
            type="range"
            min={0}
            max={1000}
            value={Math.round(progress * 1000)}
            onChange={(e) => seek(Number(e.target.value) / 1000)}
            aria-label="Momento del vuelo"
          />
          <Segmented
            value={speed}
            onChange={(v) => {
              setSpeed(v);
              stop();
              restart(v);
              play();
            }}
            options={[
              { value: "0.6", label: "Rápido" },
              { value: "1", label: "Normal" },
              { value: "1.5", label: "Lento" },
            ]}
          />
          <button
            className="btn primary small"
            onClick={() => {
              stop();
              setSharing(true);
            }}
          >
            <Share2 size={16} /> Compartir en 3D
          </button>
        </footer>
      )}
      {sharing && <ShareVideoDialog source={source} speed={Number(speed)} onClose={() => setSharing(false)} />}
    </div>
  );
}
