import type { GeoPoint } from "./plan";

/**
 * Dónde está el sol (ecuaciones de la NOAA, port de `SunPosition.swift`), para la luz del mapa a la
 * hora de la salida.
 */
export function sunElevation(point: GeoPoint, date: number): number {
  const r = Math.PI / 180;
  const julianDay = date / 86_400_000 + 2_440_587.5;
  const t = (julianDay - 2_451_545) / 36_525;
  const meanLongitude = (280.46646 + t * (36_000.76983 + t * 0.0003032)) % 360;
  const meanAnomaly = 357.52911 + t * (35_999.05029 - 0.0001537 * t);
  const eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
  const m = meanAnomaly * r;
  const center = Math.sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) + Math.sin(2 * m) * (0.019993 - 0.000101 * t) + Math.sin(3 * m) * 0.000289;
  const omega = (125.04 - 1934.136 * t) * r;
  const longitude = (meanLongitude + center - 0.00569 - 0.00478 * Math.sin(omega)) * r;
  const obliquity0 = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60;
  const obliquity = (obliquity0 + 0.00256 * Math.cos(omega)) * r;
  const declination = Math.asin(Math.sin(obliquity) * Math.sin(longitude));
  const y = Math.tan(obliquity / 2) ** 2;
  const l0 = meanLongitude * r;
  const equationOfTime =
    (4 / r) *
    (y * Math.sin(2 * l0) -
      2 * eccentricity * Math.sin(m) +
      4 * eccentricity * y * Math.sin(m) * Math.cos(2 * l0) -
      0.5 * y * y * Math.sin(4 * l0) -
      1.25 * eccentricity * eccentricity * Math.sin(2 * m));
  const minutes = ((julianDay + 0.5) % 1) * 1440;
  let trueSolarTime = (minutes + equationOfTime + 4 * point.lon) % 1440;
  if (trueSolarTime < 0) trueSolarTime += 1440;
  let hourAngle = trueSolarTime / 4 - 180;
  if (hourAngle < -180) hourAngle += 360;
  const lat = point.lat * r;
  const cosZenith = Math.sin(lat) * Math.sin(declination) + Math.cos(lat) * Math.cos(declination) * Math.cos(hourAngle * r);
  return 90 - Math.acos(Math.min(1, Math.max(-1, cosZenith))) / r;
}

/** Luz de Mapbox Standard: día sobre 6°, noche bajo −6° y, entre medias, amanecer o atardecer. */
export function lightPreset(point: GeoPoint, date: number): "day" | "night" | "dawn" | "dusk" {
  const now = sunElevation(point, date);
  if (now > 6) return "day";
  if (now < -6) return "night";
  return sunElevation(point, date + 600_000) > now ? "dawn" : "dusk";
}

/** Altura del centro del sol en la salida y la puesta oficiales (refracción y radio del disco). */
const HORIZON = -0.833;

/**
 * La puesta de sol del día de `day` en ese punto (`null` en el sol de medianoche o la noche
 * polar). `offsetMinutes` es el huso del día (por defecto, el del navegador).
 */
export function sunset(point: GeoPoint, day: number, offsetMinutes = -new Date(day).getTimezoneOffset()): number | null {
  return crossing(point, day, offsetMinutes, 12, false);
}

/** La salida del sol de ese día en ese punto. */
export function sunrise(point: GeoPoint, day: number, offsetMinutes = -new Date(day).getTimezoneOffset()): number | null {
  return crossing(point, day, offsetMinutes, 0, true);
}

/** Busca en pasos de 10 min durante 14 h desde la hora local y afina al minuto (como la app). */
function crossing(point: GeoPoint, day: number, offsetMinutes: number, fromHour: number, rising: boolean): number | null {
  const local = new Date(day + offsetMinutes * 60_000);
  const start = Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate(), fromHour) - offsetMinutes * 60_000;
  const above = (t: number) => sunElevation(point, t) > HORIZON;
  const end = start + 14 * 3_600_000;
  for (let t = start; t < end; t += 600_000) {
    const next = t + 600_000;
    if (above(t) !== above(next) && above(next) === rising) {
      let fine = t;
      while (fine < next && above(fine) !== rising) fine += 60_000;
      return fine;
    }
  }
  return null;
}
