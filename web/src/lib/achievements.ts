import type { Badge, BadgeTier, Challenge, ChallengeMetric } from "../api/types";
import { fmtDateShort, fmtInt } from "./format";

/** Textos de emblemas y retos, como `Achievements.swift`. */
export const TIER_TITLE: Record<BadgeTier, string> = { bronze: "Bronce", silver: "Plata", gold: "Oro", special: "Especial", legend: "Leyenda" };

export const METRIC_TITLE: Record<ChallengeMetric, string> = {
  elevation_gain: "Desnivel positivo",
  distance: "Distancia",
  summits: "Cimas",
  unique_peaks: "Cimas distintas",
  activities: "Salidas",
  active_weeks: "Semanas con salida",
  high_summits: "Cimas altas",
  sunrise_summits: "Cimas al amanecer",
  max_activity_gain: "Desnivel en una actividad",
};

export const METRIC_UNIT: Record<ChallengeMetric, string> = {
  elevation_gain: "m D+",
  max_activity_gain: "m D+",
  distance: "km",
  summits: "cimas",
  unique_peaks: "cimas",
  high_summits: "cimas",
  sunrise_summits: "cimas",
  activities: "salidas",
  active_weeks: "semanas",
};

/** Las que se pueden elegir al crear un reto propio. */
export const CREATABLE: ChallengeMetric[] = ["elevation_gain", "distance", "summits", "unique_peaks", "activities", "active_weeks"];

/** La distancia viaja en metros. */
export const metricDisplay = (m: ChallengeMetric, v: number) => fmtInt(m === "distance" ? Math.floor(v / 1000) : v);

/** «6.200 / 8.849 m» de un emblema. */
export function badgeProgressText(b: Badge): string | null {
  const p = b.progress;
  if (!p) return null;
  if (p.target === 1) return `${Math.floor(p.value)} / 1`;
  const km = ["km-100", "km-1000", "ultra"].includes(b.id);
  const unit = (v: number) => fmtInt(km ? v / 1000 : v);
  const suffix = km
    ? " km"
    : ["alt-2000", "alt-3000", "alt-4000", "gain-10k", "everest", "everest-10", "long-day", "everesting", "hundred-k"].includes(b.id)
      ? " m"
      : ["king-pyrenees", "lord-alps", "iberian-slam"].includes(b.id)
        ? " cimas"
        : ["streak-4", "streak-12"].includes(b.id)
          ? " sem."
          : "";
  return `${unit(p.value)} / ${unit(p.target)}${suffix}`;
}

/** Medalla del reto: la Leyenda lleva su emblema; el oficial, la suya; el propio, una genérica. */
export function medalIcon(c: Pick<Challenge, "badgeId" | "official" | "slug" | "kind" | "metric">): string {
  if (c.badgeId) return `badge-${c.badgeId}`;
  if (c.official && c.slug) return `challenge-${c.slug}`;
  if (c.kind === "peaks") return "challenge-generic-peaks";
  const m = c.metric && CREATABLE.includes(c.metric) ? c.metric : "summits";
  return `challenge-generic-${m}`;
}

export function challengeValue(c: Challenge): { value: string; target: string; unit: string } {
  const p = c.progress ?? { value: 0, target: c.target ?? 0 };
  if (c.kind === "peaks") return { value: fmtInt(p.value), target: fmtInt(p.target), unit: "cimas" };
  if (p.target === 1) return { value: fmtInt(p.value), target: "1", unit: "" };
  const m = c.metric ?? "summits";
  return { value: metricDisplay(m, p.value), target: metricDisplay(m, p.target), unit: METRIC_UNIT[m] ?? "" };
}

/** «Quedan 35 días», «Empieza el 21 jun», «Terminado». */
export function periodText(c: Challenge, now = Date.now()): string | null {
  const p = c.progress;
  if (!p) return null;
  if (p.status === "upcoming") return p.periodStart ? `Empieza el ${fmtDateShort(p.periodStart)}` : null;
  if (p.status === "ended") return "Terminado";
  if (!p.periodEnd) return null;
  const days = Math.floor((p.periodEnd - now) / 86_400_000);
  if (days <= 0) return "Último día";
  return days === 1 ? "Queda 1 día" : `Quedan ${days} días`;
}

/** «Cada mes», «Cada año», «Del 1 jun al 30 sept»… */
export function periodKind(c: Challenge): string {
  if (c.recurrence === "monthly") return "Cada mes";
  if (c.recurrence === "yearly") {
    const p = c.progress;
    if (p && c.window && p.periodStart && p.periodEnd) return `Del ${fmtDateShort(p.periodStart)} al ${fmtDateShort(p.periodEnd - 1)}`;
    return "Cada año";
  }
  if (c.startsAt && c.endsAt) return `Del ${fmtDateShort(c.startsAt)} al ${fmtDateShort(c.endsAt)}`;
  return c.kind === "peaks" ? "Sin fecha límite" : "Sin fecha";
}
