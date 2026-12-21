import { useMemo, useRef, useState } from "react";
import type { TrackPoint } from "../kit/types";
import { slopeColor } from "../kit/analysis";
import { cumulative } from "../lib/track";
import { fmtInt, fmtKm, fmtTime } from "../lib/format";

/**
 * Perfil de elevación (como `ScrubbableProfile` en la app): una sola serie, área con el color de
 * la pendiente de cada tramo, cruz y cifra al pasar el ratón. `onHover` lleva el índice del punto
 * para marcarlo en el mapa.
 */
export function ElevationProfile({
  points,
  summits = [],
  height = 180,
  onHover,
}: {
  points: TrackPoint[];
  summits?: { index: number; name: string }[];
  height?: number;
  onHover?: (index: number | null) => void;
}) {
  const ref = useRef<SVGSVGElement>(null);
  const [hover, setHover] = useState<number | null>(null);
  const width = 1000;
  const pad = { top: 12, bottom: 22, left: 0, right: 0 };

  const model = useMemo(() => {
    const pts = points.filter((p) => p.ele != null);
    if (pts.length < 2) return null;
    const cum = cumulative(pts);
    const total = cum.at(-1)!;
    let min = Infinity, max = -Infinity;
    for (const p of pts) {
      min = Math.min(min, p.ele!);
      max = Math.max(max, p.ele!);
    }
    const span = Math.max(50, max - min);
    const lo = min - span * 0.08;
    const hi = max + span * 0.12;
    const x = (d: number) => (total ? (d / total) * width : 0);
    const y = (e: number) => pad.top + (1 - (e - lo) / (hi - lo)) * (height - pad.top - pad.bottom);
    const base = height - pad.bottom;
    // Tramos de ~100 m coloreados por pendiente
    const bands: { d: string; color: string }[] = [];
    let s = 0;
    for (let i = 1; i < pts.length; i++) {
      if (cum[i]! - cum[s]! < 100 && i !== pts.length - 1) continue;
      const len = cum[i]! - cum[s]!;
      const grade = len > 0 ? ((pts[i]!.ele! - pts[s]!.ele!) / len) * 100 : 0;
      let d = `M${x(cum[s]!)},${base}`;
      for (let k = s; k <= i; k++) d += ` L${x(cum[k]!)},${y(pts[k]!.ele!)}`;
      d += ` L${x(cum[i]!)},${base} Z`;
      bands.push({ d, color: slopeColor(grade) });
      s = i;
    }
    const line = pts.map((p, i) => `${i ? "L" : "M"}${x(cum[i]!)},${y(p.ele!)}`).join(" ");
    // Marcas del eje: cada 1, 2, 5 o 10 km
    const step = [1000, 2000, 5000, 10000, 20000].find((s) => total / s <= 8) ?? 50000;
    const ticks: number[] = [];
    for (let d = step; d < total; d += step) ticks.push(d);
    return { pts, cum, total, x, y, bands, line, ticks, min, max, base };
  }, [points, height]);

  if (!model) return null;
  const { pts, cum, x, y, bands, line, ticks, base } = model;
  // Los índices de `points` (con y sin altitud) a los de `pts`
  const indexMap = new Map<TrackPoint, number>(pts.map((p, i) => [p, i]));

  const onMove = (clientX: number) => {
    const rect = ref.current!.getBoundingClientRect();
    const d = ((clientX - rect.left) / rect.width) * model.total;
    let lo = 0, hi = cum.length - 1;
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (cum[mid]! < d) lo = mid;
      else hi = mid;
    }
    const i = d - cum[lo]! < cum[hi]! - d ? lo : hi;
    setHover(i);
    onHover?.(points.indexOf(pts[i]!));
  };
  const h = hover != null ? pts[hover]! : null;

  return (
    <div className="profile">
      <svg
        ref={ref}
        viewBox={`0 0 ${width} ${height}`}
        preserveAspectRatio="none"
        role="img"
        aria-label={`Perfil de elevación: de ${fmtInt(model.min)} a ${fmtInt(model.max)} m en ${fmtKm(model.total)} km`}
        onMouseMove={(e) => onMove(e.clientX)}
        onMouseLeave={() => {
          setHover(null);
          onHover?.(null);
        }}
      >
        {ticks.map((t) => (
          <line key={t} x1={x(t)} x2={x(t)} y1={pad.top} y2={base} className="grid" vectorEffect="non-scaling-stroke" />
        ))}
        {bands.map((b, i) => (
          <path key={i} d={b.d} fill={b.color} opacity={0.32} />
        ))}
        <path d={line} fill="none" stroke="var(--text)" strokeWidth={2} vectorEffect="non-scaling-stroke" strokeLinejoin="round" />
        <line x1={0} x2={width} y1={base} y2={base} className="axis" vectorEffect="non-scaling-stroke" />
        {h && hover != null && (
          <line x1={x(cum[hover]!)} x2={x(cum[hover]!)} y1={pad.top} y2={base} className="crosshair" vectorEffect="non-scaling-stroke" />
        )}
      </svg>
      {/* Las cimas, en HTML para que no se deformen con el ancho */}
      {summits.map((s) => {
        const p = points[s.index];
        const i = p ? indexMap.get(p) : undefined;
        if (i == null) return null;
        return <span key={s.index} className="summit-dot" title={s.name} style={{ left: `${(x(cum[i]!) / width) * 100}%`, top: y(pts[i]!.ele!) }} />;
      })}
      <div className="profile-axis num">
        {ticks.map((t) => (
          <span key={t} style={{ left: `${(x(t) / width) * 100}%` }}>
            {fmtInt(t / 1000)} km
          </span>
        ))}
      </div>
      {h && hover != null && (
        <div className="profile-tip num" style={{ left: `clamp(48px, ${(x(cum[hover]!) / width) * 100}%, calc(100% - 48px))` }}>
          <b>{fmtInt(h.ele!)} m</b>
          <span>
            {fmtKm(cum[hover]!)} km{h.time ? ` · ${fmtTime(h.time)}` : ""}
          </span>
        </div>
      )}
    </div>
  );
}
