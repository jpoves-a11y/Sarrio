import { useState } from "react";

/**
 * Barras de una sola serie (desnivel por mes o por año): finas, con la punta redondeada y ancladas
 * a la línea base, una cuadrícula discreta y la cifra al pasar el ratón. Sin leyenda (una serie).
 * Lleva una tabla oculta para lectores de pantalla.
 */
export function BarChart({
  data,
  format,
  unit,
  height = 200,
  highlight,
  label,
}: {
  data: { key: string; label: string; value: number; detail?: string }[];
  format: (v: number) => string;
  unit: string;
  height?: number;
  highlight?: string;
  label: string;
}) {
  const [hover, setHover] = useState<number | null>(null);
  const dataMax = Math.max(0, ...data.map((d) => d.value));
  const max = Math.max(1, dataMax);
  // Cuadrícula en números redondos (y ninguna si no hay datos)
  const step = Math.max(1, niceStep(max / 3));
  const lines: number[] = [];
  if (dataMax > 0) for (let v = step; v <= max; v += step) lines.push(v);
  const top = 14;
  const plot = height - top;
  const y = (v: number) => top + plot - (v / max) * plot;

  return (
    <div className="bars" style={{ height: height + 22 }}>
      <div className="bars-plot" style={{ height }}>
        {lines.map((v) => (
          <div key={v} className="bars-grid" style={{ top: y(v) }}>
            <span className="num">{format(v)}</span>
          </div>
        ))}
        <div className="bars-row" style={{ top }}>
          {data.map((d, i) => (
            <div
              key={d.key}
              className={`bar-col ${hover === i ? "hover" : ""}`}
              onMouseEnter={() => setHover(i)}
              onMouseLeave={() => setHover(null)}
            >
              <div
                className={`bar ${d.key === highlight ? "now" : ""}`}
                style={{ height: Math.max(d.value > 0 ? 3 : 0, plot - (y(d.value) - top)) }}
              />
              {hover === i && (
                <div className="bar-tip num">
                  <b>
                    {format(d.value)} {unit}
                  </b>
                  <span>
                    {d.label}
                    {d.detail ? ` · ${d.detail}` : ""}
                  </span>
                </div>
              )}
            </div>
          ))}
        </div>
      </div>
      <div className="bars-labels">
        {data.map((d) => (
          <span key={d.key}>{d.label}</span>
        ))}
      </div>
      <table className="visually-hidden">
        <caption>{label}</caption>
        <tbody>
          {data.map((d) => (
            <tr key={d.key}>
              <th>{d.label}</th>
              <td>
                {format(d.value)} {unit}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function niceStep(raw: number): number {
  if (raw <= 0) return 1;
  const p = 10 ** Math.floor(Math.log10(raw));
  const n = raw / p;
  return (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p;
}
