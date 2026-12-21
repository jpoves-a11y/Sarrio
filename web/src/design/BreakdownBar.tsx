import { routeDistance } from "../kit/trails/labels";

export interface BreakdownItem {
  label: string;
  meters: number;
  color: string;
}

/**
 * Una barra repartida por colores con su leyenda (tipo de camino, superficie, dificultad, pendiente),
 * como `BreakdownBar` en la app. `sorted`: de más a menos metros.
 */
export function BreakdownBar({ title, items, sorted = true }: { title: string; items: BreakdownItem[]; sorted?: boolean }) {
  const shown = (sorted ? [...items].sort((a, b) => b.meters - a.meters) : items).filter((i) => i.meters > 0);
  const total = shown.reduce((s, i) => s + i.meters, 0);
  if (!shown.length || total <= 0) return null;
  const share = (i: BreakdownItem) => i.meters / total;
  return (
    <div className="breakdown" role="group" aria-label={title}>
      <div className="breakdown-title">{title}</div>
      <div className="breakdown-bar">
        {shown.map((i) => (
          <span key={i.label} style={{ flexGrow: share(i), background: i.color }} title={i.label} />
        ))}
      </div>
      <div className="breakdown-legend">
        {shown
          .filter((i) => share(i) >= 0.01)
          .map((i) => (
            <div key={i.label} className="breakdown-row">
              <span className="swatch" style={{ background: i.color }} />
              <span className="grow">{i.label}</span>
              <span className="num muted">{routeDistance(i.meters)}</span>
              <b className="num">{Math.round(share(i) * 100)} %</b>
            </div>
          ))}
      </div>
    </div>
  );
}
