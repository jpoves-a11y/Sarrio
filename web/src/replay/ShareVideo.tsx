import { useEffect, useMemo, useRef, useState } from "react";
import { Download, Share2, Video } from "lucide-react";
import type { PeakRef } from "../api/types";
import { Dialog, ErrorBox } from "../design/components";
import type { TrackPoint } from "../kit/types";
import { fmtInt } from "../lib/format";
import { mapLook } from "../map/mapLook";
import { canEncodeMp4, renderReplayVideo, VIDEO_FORMATS, type VideoFormatId, type VideoProgress, type VideoResult } from "./video";
import { cachedVideo, saveVideo } from "./videoCache";

/**
 * «Compartir en 3D»: elegir el formato, crear el vídeo (con su progreso y lo que falta) y, al
 * terminar, verlo, descargarlo o compartirlo (Web Share con el archivo, si el navegador lo deja).
 */
export interface FlightSource {
  title: string;
  /** La fecha o lo que se ponga debajo del título (p. ej. «Ruta por hacer · 5 h 20 min»). */
  date: string;
  track: TrackPoint[];
  peaks: PeakRef[];
  /** Para la luz del sol (ms); `null` en las rutas por hacer: luz de día. */
  startAt: number | null;
  durationS: number | null;
  /** Para guardar el vídeo hecho: la misma salida (o ruta y hora de salida) da el mismo vídeo. */
  cacheKey?: string;
}

export function ShareVideoDialog({ source, speed, onClose }: { source: FlightSource; speed: number; onClose: () => void }) {
  const [format, setFormat] = useState<VideoFormatId>("vertical");
  const [progress, setProgress] = useState<VideoProgress | null>(null);
  const [result, setResult] = useState<VideoResult | null>(null);
  const [fromCache, setFromCache] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  const abort = useRef<AbortController | null>(null);
  const title = source.title;
  const url = useMemo(() => (result ? URL.createObjectURL(result.blob) : null), [result]);
  useEffect(() => () => void (url && URL.revokeObjectURL(url)), [url]);
  useEffect(() => () => abort.current?.abort(), []);

  const fileName = `sarrio-${title.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "vuelo"}.${result?.extension ?? "mp4"}`;
  const file = useMemo(() => (result ? new File([result.blob], fileName, { type: result.mime }) : null), [result, fileName]);
  const canShare = !!file && typeof navigator.canShare === "function" && navigator.canShare({ files: [file] });

  const start = async () => {
    setError(null);
    setResult(null);
    setFromCache(false);
    // El mismo vuelo, formato, aspecto del mapa, velocidad y título: el que ya se hizo
    const key = source.cacheKey ? [source.cacheKey, format, mapLook.get().kind, speed, title].join("|") : null;
    if (key) {
      const saved = await cachedVideo(key);
      if (saved) {
        setFromCache(true);
        setResult({ blob: saved.blob, mime: saved.mime, extension: saved.extension, seconds: saved.seconds, took: saved.took });
        return;
      }
    }
    const controller = new AbortController();
    abort.current = controller;
    setProgress({ phase: "map", fraction: 0, remaining: null });
    try {
      const r = await renderReplayVideo({
        title,
        date: source.date,
        track: source.track,
        peaks: source.peaks,
        startAt: source.startAt,
        durationS: source.durationS,
        speed,
        format,
        signal: controller.signal,
        onProgress: setProgress,
      });
      setResult(r);
      if (key) void saveVideo({ key, ...r });
    } catch (e) {
      if ((e as Error).name !== "AbortError") setError(e as Error);
    } finally {
      setProgress(null);
    }
  };

  const busy = progress != null;
  return (
    <Dialog
      title="Compartir en 3D"
      onClose={() => {
        abort.current?.abort();
        onClose();
      }}
    >
      {result && url ? (
        <div className="share-result">
          <video className={`share-preview ${format}`} src={url} controls autoPlay muted loop playsInline />
          <p className="muted" style={{ fontSize: 13 }}>
            {fromCache ? `${fmtInt(result.seconds)} s de vídeo, el que ya habías creado.` : `${fmtInt(result.seconds)} s de vídeo, creado en ${fmtInt(result.took)} s.`}
          </p>
          <div className="actions" style={{ marginTop: 8 }}>
            <a className="btn secondary" href={url} download={fileName}>
              <Download size={16} /> Descargar
            </a>
            {canShare && (
              <button className="btn primary" onClick={() => void navigator.share({ files: [file!], title }).catch(() => undefined)}>
                <Share2 size={16} /> Compartir
              </button>
            )}
          </div>
        </div>
      ) : (
        <>
          <p className="muted" style={{ marginBottom: 14 }}>
            El vuelo de tu salida en un vídeo con tus cifras, listo para subir a tus redes.
          </p>
          <div className="format-grid">
            {(Object.keys(VIDEO_FORMATS) as VideoFormatId[]).map((id) => (
              <button key={id} className={`format-card ${format === id ? "on" : ""}`} disabled={busy} onClick={() => setFormat(id)}>
                <span className={`format-shape ${id}`} />
                <b>{VIDEO_FORMATS[id].label}</b>
                <small>{VIDEO_FORMATS[id].hint}</small>
              </button>
            ))}
          </div>
          {busy && (
            <div style={{ marginTop: 18 }}>
              <div className="progress">
                <div className="bar" style={{ width: `${Math.max(2, progress.fraction * 100)}%` }} />
              </div>
              <div className="progress-meta muted num">
                <span>{progress.phase === "map" ? "Cargando el mapa…" : progress.phase === "frames" ? "Creando el vídeo…" : "Terminando…"}</span>
                <span>
                  {Math.floor(progress.fraction * 100)} %{progress.remaining != null ? ` · quedan ${fmtInt(Math.max(1, progress.remaining))} s` : ""}
                </span>
              </div>
              <p className="muted" style={{ fontSize: 12, marginTop: 8 }}>Deja esta pestaña abierta mientras se crea.</p>
            </div>
          )}
          {!canEncodeMp4() && !busy && (
            <p className="muted" style={{ fontSize: 12, marginTop: 12 }}>Este navegador lo grabará en directo, en WebM. En Chrome, Edge o Safari sale en MP4 y más rápido.</p>
          )}
          {error && <ErrorBox error={error} />}
          <div className="actions">
            {busy ? (
              <button className="btn secondary" onClick={() => abort.current?.abort()}>
                Cancelar
              </button>
            ) : (
              <button className="btn primary" onClick={start}>
                <Video size={16} /> Crear vídeo
              </button>
            )}
          </div>
        </>
      )}
    </Dialog>
  );
}
