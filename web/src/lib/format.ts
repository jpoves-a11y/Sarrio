/** Formatos en español de España, como la app. */

// «3.404» como en la app: en español, Intl no agrupa los números de cuatro cifras si no se le pide
const int = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0, useGrouping: "always" } as Intl.NumberFormatOptions);
const one = new Intl.NumberFormat("es-ES", { minimumFractionDigits: 1, maximumFractionDigits: 1, useGrouping: "always" } as Intl.NumberFormatOptions);

export const fmtInt = (v: number) => int.format(Math.round(v));

/** 2.345 (m), sin unidad. */
export const fmtMeters = (m: number | null | undefined) => (m == null ? "—" : fmtInt(m));

/** 12,4 (km), sin unidad. Por debajo de 10 km, con un decimal. */
export function fmtKm(m: number | null | undefined): string {
  if (m == null) return "—";
  const km = m / 1000;
  return km < 100 ? one.format(km) : fmtInt(km);
}

/** «5 h 12 min», «48 min». */
export function fmtDuration(s: number | null | undefined): string {
  if (s == null || !Number.isFinite(s)) return "—";
  // Se redondea el total a minutos antes de partirlo: 59 min 50 s es «1 h», no «60 min»
  const total = Math.round(s / 60);
  const h = Math.floor(total / 60);
  const m = total % 60;
  if (h === 0) return `${m} min`;
  return m === 0 ? `${h} h` : `${h} h ${m} min`;
}

/** Horas y minutos para cifras: «5:12». */
export function fmtHours(s: number | null | undefined): string {
  if (s == null) return "—";
  const total = Math.round(s / 60);
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`;
}

const dateLong = new Intl.DateTimeFormat("es-ES", { day: "numeric", month: "long", year: "numeric" });
const dateShort = new Intl.DateTimeFormat("es-ES", { day: "numeric", month: "short", year: "numeric" });
const dateTime = new Intl.DateTimeFormat("es-ES", { day: "numeric", month: "long", year: "numeric", hour: "2-digit", minute: "2-digit" });
const monthYear = new Intl.DateTimeFormat("es-ES", { month: "long", year: "numeric" });
const time = new Intl.DateTimeFormat("es-ES", { hour: "2-digit", minute: "2-digit" });

export const fmtDate = (ms: number) => dateLong.format(ms);
export const fmtDateShort = (ms: number) => dateShort.format(ms).replace(".", "");
export const fmtDateTime = (ms: number) => dateTime.format(ms);
export const fmtMonthYear = (ms: number) => monthYear.format(ms);
export const fmtTime = (ms: number) => time.format(ms);

/** «hace 3 h», «ayer», «12 mar 2025». */
export function fmtRelative(ms: number, now = Date.now()): string {
  const s = Math.max(0, (now - ms) / 1000);
  if (s < 60) return "ahora";
  if (s < 3600) return `hace ${Math.floor(s / 60)} min`;
  if (s < 86400) return `hace ${Math.floor(s / 3600)} h`;
  if (s < 2 * 86400) return "ayer";
  if (s < 7 * 86400) return `hace ${Math.floor(s / 86400)} días`;
  return fmtDateShort(ms);
}

/** Plural sencillo: `plural(3, "cima", "cimas")` → «3 cimas». */
export const plural = (n: number, one: string, many: string) => `${fmtInt(n)} ${n === 1 ? one : many}`;
