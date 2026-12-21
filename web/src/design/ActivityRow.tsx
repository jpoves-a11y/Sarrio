import { Link } from "react-router";
import type { Activity } from "../api/types";
import { sportTitle } from "../kit/sport";
import { fmtDateShort, fmtDuration, fmtKm, fmtMeters } from "../lib/format";
import { SportIcon } from "./sport";
import { stagger } from "./components";

/** Una salida en una lista: deporte, título, fecha, cifras y sus cimas. */
export function ActivityRow({ activity, index = 0 }: { activity: Activity; index?: number }) {
  const ascents = activity.ascents ?? [];
  return (
    <Link to={`/actividad/${activity.id}`} className="row-item link activity-row appear" style={stagger(index)}>
      <div className="sport-badge">
        <SportIcon sport={activity.sportType} />
      </div>
      <div className="grow">
        <div className="title">{activity.title ?? sportTitle(activity.sportType)}</div>
        <div className="meta">
          {fmtDateShort(activity.startAt)} · {sportTitle(activity.sportType)}
        </div>
        {ascents.length > 0 && (
          <div className="summit-tags">
            {ascents.slice(0, 4).map((a) => (
              <span key={a.id} className="chip accent">
                {a.peak.nameEs ?? a.peak.name}
                {a.peak.ele != null && <span className="num"> · {fmtMeters(a.peak.ele)}</span>}
              </span>
            ))}
            {ascents.length > 4 && <span className="chip">+{ascents.length - 4}</span>}
          </div>
        )}
      </div>
      <div className="row-figures num">
        <span>
          <b>{fmtKm(activity.distanceM)}</b> km
        </span>
        <span>
          <b>{fmtMeters(activity.elevGainM)}</b> m
        </span>
        <span className="muted">{fmtDuration(activity.durationS)}</span>
      </div>
    </Link>
  );
}
