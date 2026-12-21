import { useState } from "react";
import { Link } from "react-router";
import { Pencil, TrendingUp } from "lucide-react";
import { api } from "../api/api";
import type { UserStats } from "../api/types";
import { useSession } from "../auth/session";
import { BarChart } from "../design/BarChart";
import { Avatar, ErrorBox, Loading, SectionHeader, Segmented, StatRow, stagger } from "../design/components";
import { fmtDateShort, fmtHours, fmtInt, fmtKm, fmtMeters, plural } from "../lib/format";
import { useAsync } from "../lib/useAsync";
import { ActivityList } from "./Summits";

const MONTHS = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sept", "oct", "nov", "dic"];

/** Tu perfil: quién eres, tus cifras por año (como `StatsView`) y todas tus salidas. */
export function Profile() {
  const { me } = useSession();
  const thisYear = new Date().getFullYear();
  const [year, setYear] = useState<number | null>(thisYear);
  // Si este año aún no hay salidas, se abre el último año con salidas
  const [picked, setPicked] = useState(false);
  const stats = useAsync(() => api.stats(year), [year]);
  const latest = stats.data?.years.length ? Math.max(...stats.data.years) : null;
  if (!picked && stats.data && year === thisYear && stats.data.totals.activities === 0 && latest != null && latest !== thisYear) {
    setPicked(true);
    setYear(latest);
  }
  if (!me) return null;

  return (
    <div className="page">
      <header className="profile-head appear">
        <Avatar user={me} size={84} />
        <div className="grow">
          <h1>{me.displayName}</h1>
          <div className="muted">
            @{me.username}
            {me.city ? ` · ${me.city}` : ""}
          </div>
          {me.bio && <p style={{ marginTop: 6 }}>{me.bio}</p>}
        </div>
        <Link to="/ajustes" className="btn secondary small">
          <Pencil size={15} /> Editar perfil
        </Link>
      </header>

      <SectionHeader
        title="Estadísticas"
        trailing={
          stats.data && (
            <Segmented
              value={year == null ? "all" : String(year)}
              onChange={(v) => {
                setPicked(true);
                setYear(v === "all" ? null : Number(v));
              }}
              options={[
                ...[...new Set([thisYear, ...stats.data.years])]
                  .sort((a, b) => b - a)
                  .slice(0, 4)
                  .map((y) => ({ value: String(y), label: String(y) })),
                { value: "all", label: "Siempre" },
              ]}
            />
          )
        }
      />
      {stats.loading && !stats.data ? <Loading /> : stats.error ? <ErrorBox error={stats.error} retry={stats.reload} /> : <StatsBlock stats={stats.data!} />}

      <SectionHeader title="Tus salidas" />
      <ActivityList />
    </div>
  );
}

function change(now: number, before: number | undefined): string | null {
  if (!before) return null;
  const pct = Math.round(((now - before) / before) * 100);
  return pct === 0 ? "igual que el año anterior" : `${pct > 0 ? "+" : ""}${pct} % que el año anterior`;
}

function StatsBlock({ stats }: { stats: UserStats }) {
  const t = stats.totals;
  const prev = stats.previousTotals;
  const currentMonth = new Date().getMonth() + 1;
  const isThisYear = stats.year === new Date().getFullYear();
  const bars =
    stats.year == null
      ? stats.yearly.map((y) => ({ key: String(y.year), label: String(y.year), value: y.gain, detail: plural(y.activities, "salida", "salidas") }))
      : Array.from({ length: 12 }, (_, i) => {
          const m = stats.monthly.find((x) => x.month === i + 1);
          return { key: String(i + 1), label: MONTHS[i]!, value: m?.gain ?? 0, detail: m ? plural(m.activities, "salida", "salidas") : undefined };
        });
  const r = stats.records;
  const records = [
    r.highestPeak && { label: "Cima más alta", value: `${r.highestPeak.name}${r.highestPeak.ele != null ? ` · ${fmtMeters(r.highestPeak.ele)} m` : ""}`, date: r.highestPeak.date, to: `/pico/${r.highestPeak.peakId}` },
    r.gain && { label: "Más desnivel", value: `${fmtMeters(r.gain.value)} m`, date: r.gain.date, to: `/actividad/${r.gain.activityId}` },
    r.distance && { label: "Más distancia", value: `${fmtKm(r.distance.value)} km`, date: r.distance.date, to: `/actividad/${r.distance.activityId}` },
    r.duration && { label: "Más tiempo", value: fmtHours(r.duration.value), date: r.duration.date, to: `/actividad/${r.duration.activityId}` },
    r.climbRate && { label: "Subida más rápida", value: `${fmtInt(r.climbRate.value)} m/h`, date: r.climbRate.date, to: `/actividad/${r.climbRate.activityId}` },
  ].filter(Boolean) as { label: string; value: string; date: number; to: string }[];

  return (
    <div className="stats-layout">
      <div>
        <div className="appear">
          <span className="hero-value num">{fmtInt(t.gain)}</span>
          <span className="muted" style={{ fontSize: 18, fontWeight: 600, marginLeft: 6 }}>
            m D+
          </span>
          {prev && change(t.gain, prev.gain) && (
            <div className="muted" style={{ fontSize: 13, display: "flex", gap: 4, alignItems: "center" }}>
              <TrendingUp size={14} /> {change(t.gain, prev.gain)}
            </div>
          )}
        </div>
        <div className="card boxed appear" style={{ ...stagger(1), marginTop: 16 }}>
          <StatRow
            stats={[
              { label: "Distancia", value: fmtKm(t.distance), unit: "km" },
              { label: "Tiempo", value: fmtHours(t.durationS), unit: "h" },
              { label: "Salidas", value: fmtInt(t.activities) },
            ]}
          />
          <div className="divider" />
          <StatRow
            stats={[
              { label: "Cimas", value: fmtInt(t.summits) },
              { label: "Picos distintos", value: fmtInt(t.uniquePeaks) },
              { label: "Racha", value: fmtInt(stats.streak.current), unit: `sem. · mejor ${stats.streak.best}` },
            ]}
          />
        </div>
        <div style={{ marginTop: 24 }}>
          <div className="muted" style={{ fontSize: 12, fontWeight: 600, marginBottom: 6 }}>
            {stats.year == null ? "Desnivel por año" : "Desnivel por mes"}
          </div>
          <BarChart
            data={bars}
            format={fmtInt}
            unit="m"
            highlight={isThisYear ? String(currentMonth) : stats.year == null ? String(new Date().getFullYear()) : undefined}
            label={stats.year == null ? "Desnivel positivo por año" : `Desnivel positivo por mes en ${stats.year}`}
          />
        </div>
      </div>
      <aside>
        {records.length > 0 && (
          <>
            <SectionHeader title="Récords" />
            <div className="list">
              {records.map((rec, i) => (
                <Link key={rec.label} to={rec.to} className="row-item link appear" style={stagger(i)}>
                  <div className="grow">
                    <div className="meta">{rec.label}</div>
                    <div className="title num">{rec.value}</div>
                  </div>
                  <span className="muted" style={{ fontSize: 12 }}>
                    {fmtDateShort(rec.date)}
                  </span>
                </Link>
              ))}
            </div>
          </>
        )}
        <Leaderboard />
      </aside>
    </div>
  );
}

/** Clasificación del mes entre tus amigos y tú. */
function Leaderboard() {
  const [metric, setMetric] = useState<"gain" | "summits" | "distance">("gain");
  const board = useAsync(() => api.leaderboard(metric), [metric]);
  const fmt = (v: number) => (metric === "gain" ? `${fmtInt(v)} m` : metric === "distance" ? `${fmtKm(v)} km` : plural(v, "cima", "cimas"));
  return (
    <>
      <SectionHeader title="Este mes, entre amigos" />
      <Segmented
        value={metric}
        onChange={setMetric}
        options={[
          { value: "gain", label: "Desnivel" },
          { value: "summits", label: "Cimas" },
          { value: "distance", label: "Distancia" },
        ]}
      />
      <div className="list" style={{ marginTop: 8 }}>
        {(board.data?.rows ?? []).map((row, i) => (
          <Link key={row.user.id} to={row.isMe ? "/perfil" : `/u/${row.user.username}`} className={`row-item link ${row.isMe ? "me-row" : ""}`}>
            <span className="num rank">{i + 1}</span>
            <Avatar user={row.user} size={30} />
            <span className="grow title" style={{ fontSize: 14 }}>
              {row.isMe ? "Tú" : row.user.displayName}
            </span>
            <span className="num" style={{ fontWeight: 600, fontSize: 14 }}>
              {fmt(row.value)}
            </span>
          </Link>
        ))}
        {board.data && board.data.rows.length <= 1 && (
          <p className="muted" style={{ fontSize: 13, padding: "10px 0" }}>
            Añade amigos para comparar el mes.
          </p>
        )}
      </div>
    </>
  );
}
