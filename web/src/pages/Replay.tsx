import { useEffect, useMemo, useRef, useState } from "react";
import { useNavigate, useParams } from "react-router";
import { ArrowLeft, Pause, Play, RotateCcw, Share2 } from "lucide-react";
import { api } from "../api/api";
import type { ActivityDetail } from "../api/types";
import { ErrorBox, Loading, Segmented } from "../design/components";
import { ReplayDirector, type ReplayTimeline } from "../kit/replay/director";
import { sportTitle } from "../kit/sport";
import { fmtDate } from "../lib/format";
import { segmentsFrom } from "../lib/track";
import { useAsync } from "../lib/useAsync";
import { isStandard } from "../map/mapLook";
import { mapLook } from "../map/mapLook";
import { TerrainMap } from "../map/TerrainMap";
import { preloadViews, ReplayScene, replayStats } from "../replay/scene";
import { ShareVideoDialog } from "../replay/ShareVideo";

/** El vuelo 3D de una salida (como `ActivityReplayView`). */
export function ReplayPage() {
  const { id = "" } = useParams();
  const detail = useAsync(() => api.activity(id), [id]);
  if (detail.loading && !detail.data) return <Loading />;
  if (detail.error) return <div className="page"><ErrorBox error={detail.error} retry={detail.reload} /></div>;
  return <ReplayView detail={detail.data!} />;
}

type Speed = "0.6" | "1" | "1.5";

function ReplayView({ detail }: { detail: ActivityDetail }) {
  const navigate = useNavigate();
  const { activity, ascents } = detail;
  const track = useMemo(() => segmentsFrom(detail.track, activity.startAt).flat(), [detail.track, activity.startAt]);
  const peaks = useMemo(() => ascents.map((a) => a.peak), [ascents]);

  const scene = useRef<ReplayScene | null>(null);
  const timeline = useRef<ReplayTimeline | null>(null);
  const director = useRef<ReplayDirector | null>(null);
  const elapsed = useRef(0);
  const playing = useRef(false);
  const raf = useRef(0);
  const generation = useRef(0);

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
      elapsed.current += dt;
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
    s.apply(frame);
    showFrame(replayStats(s.plan, frame.trail), elapsed.current, end);
  };

  useEffect(() => () => stop(), []);

  const ready = async (map: mapboxgl.Map) => {
    const run = ++generation.current;
    stop();
    setPhase("loading");
    setPreload(0);
    try {
      const s = new ReplayScene(map, track, peaks, activity.startAt, activity.durationS, isStandard(mapLook.get().kind));
      s.setup();
      scene.current = s;
      restart();
      // Precarga del arranque (como la app): el vuelo y los primeros segundos de marcha
      await preloadViews(map, ReplayDirector.startCameras(timeline.current!), setPreload, () => run !== generation.current);
      if (run !== generation.current) return;
      restart();
      setPhase("ready");
      play();
    } catch (e) {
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
          <b>{activity.title ?? sportTitle(activity.sportType)}</b>
          <span>{fmtDate(activity.startAt)}</span>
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
      {sharing && <ShareVideoDialog detail={detail} track={track} peaks={peaks} speed={Number(speed)} onClose={() => setSharing(false)} />}
    </div>
  );
}
