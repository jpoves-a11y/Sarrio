/**
 * Cliente de Polar AccessLink v3 (https://www.polar.com/accesslink-api/).
 * - OAuth 2: autorización en flow.polar.com, token en polarremote.com (no caduca en la práctica).
 * - Hay que registrar al usuario una vez (`POST /v3/users`) antes de leer sus datos.
 * - `GET /v3/exercises` lista los entrenos de los últimos 30 días; cada uno se descarga en FIT.
 */
export const POLAR_AUTHORIZE_URL = "https://flow.polar.com/oauth2/authorization";
export const POLAR_TOKEN_URL = "https://polarremote.com/v2/oauth2/token";
export const POLAR_API = "https://www.polaraccesslink.com/v3";

export type Fetch = typeof fetch;

export interface PolarConfig {
  clientId: string;
  clientSecret: string;
  redirectUri: string;
}

export class PolarError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

export function authorizeUrl(config: PolarConfig, state: string): string {
  const params = new URLSearchParams({
    response_type: "code",
    client_id: config.clientId,
    redirect_uri: config.redirectUri,
    state,
  });
  return `${POLAR_AUTHORIZE_URL}?${params}`;
}

/** Código de autorización → token de acceso y id de usuario de Polar. */
export async function exchangeCode(fetcher: Fetch, config: PolarConfig, code: string) {
  const res = await fetcher(POLAR_TOKEN_URL, {
    method: "POST",
    headers: {
      Authorization: `Basic ${btoa(`${config.clientId}:${config.clientSecret}`)}`,
      "Content-Type": "application/x-www-form-urlencoded",
      Accept: "application/json;charset=UTF-8",
    },
    body: new URLSearchParams({ grant_type: "authorization_code", code, redirect_uri: config.redirectUri }),
  });
  if (!res.ok) throw new PolarError(`token exchange failed (${res.status})`, res.status);
  const body = (await res.json()) as { access_token?: string; x_user_id?: number | string; expires_in?: number };
  if (!body.access_token || body.x_user_id == null) throw new PolarError("token response without access_token", 502);
  return { accessToken: body.access_token, polarUserId: String(body.x_user_id), expiresIn: body.expires_in };
}

const auth = (token: string) => ({ Authorization: `Bearer ${token}` });

/** Registra al usuario en nuestra app de AccessLink (si ya lo estaba, Polar responde 409: vale igual). */
export async function registerUser(fetcher: Fetch, token: string, memberId: string) {
  const res = await fetcher(`${POLAR_API}/users`, {
    method: "POST",
    headers: { ...auth(token), "Content-Type": "application/json", Accept: "application/json" },
    body: JSON.stringify({ "member-id": memberId }),
  });
  if (!res.ok && res.status !== 409) throw new PolarError(`register failed (${res.status})`, res.status);
}

export async function deregisterUser(fetcher: Fetch, token: string, polarUserId: string) {
  const res = await fetcher(`${POLAR_API}/users/${encodeURIComponent(polarUserId)}`, { method: "DELETE", headers: auth(token) });
  if (!res.ok && res.status !== 404 && res.status !== 401) throw new PolarError(`deregister failed (${res.status})`, res.status);
}

export interface PolarExercise {
  id: string;
  startTime: string;
  utcOffsetMinutes: number | null;
  durationS: number | null;
  distanceM: number | null;
  sport: string | null;
  detailedSport: string | null;
  hasRoute: boolean;
}

/** "PT1H2M3.5S" → segundos. */
export function isoDurationSeconds(value: unknown): number | null {
  if (typeof value !== "string") return null;
  const m = /^P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:([\d.]+)S)?$/.exec(value);
  if (!m) return null;
  const [, d, h, min, s] = m;
  return Number(d ?? 0) * 86400 + Number(h ?? 0) * 3600 + Number(min ?? 0) * 60 + Number(s ?? 0);
}

export async function listExercises(fetcher: Fetch, token: string): Promise<PolarExercise[]> {
  const res = await fetcher(`${POLAR_API}/exercises`, { headers: { ...auth(token), Accept: "application/json" } });
  if (res.status === 204) return [];
  if (!res.ok) throw new PolarError(`exercises failed (${res.status})`, res.status);
  const list = (await res.json()) as Record<string, unknown>[];
  return list.map(toExercise);
}

/** Un entreno (el que avisa el webhook). */
export async function getExercise(fetcher: Fetch, token: string, id: string): Promise<PolarExercise> {
  const res = await fetcher(`${POLAR_API}/exercises/${encodeURIComponent(id)}`, { headers: { ...auth(token), Accept: "application/json" } });
  if (!res.ok) throw new PolarError(`exercise failed (${res.status})`, res.status);
  return toExercise((await res.json()) as Record<string, unknown>);
}

function toExercise(e: Record<string, unknown>): PolarExercise {
  return {
    id: String(e.id),
    startTime: String(e.start_time ?? e["start-time"] ?? ""),
    // AccessLink usa a veces guiones (start-time, has-route): se aceptan ambas formas
    utcOffsetMinutes: typeof e.start_time_utc_offset === "number" ? e.start_time_utc_offset : null,
    durationS: isoDurationSeconds(e.duration),
    distanceM: typeof e.distance === "number" ? e.distance : null,
    sport: typeof e.sport === "string" ? e.sport : null,
    detailedSport:
      typeof e.detailed_sport_info === "string" ? e.detailed_sport_info : typeof e["detailed-sport-info"] === "string" ? (e["detailed-sport-info"] as string) : null,
    hasRoute: e.has_route === true || e["has-route"] === true,
  };
}

/** Deportes de Polar que la app sube aunque no tengan ruta (como `SportType(polarSport:).isMountain`). */
export function isMountainSport(sport: string | null): boolean {
  const s = (sport ?? "").toUpperCase();
  return ["TRAIL", "HIK", "TREK", "MOUNTAINEER", "ALPIN", "BACKCOUNTRY", "SKI_TOUR", "TOURING", "SNOWSHOE", "CLIMB"].some((k) =>
    s.includes(k),
  );
}

// ---------------------------------------------------------------------------
// Webhook: Polar avisa en cuanto un entreno llega a Polar Flow (evento EXERCISE).
// Hay uno por app de AccessLink y se gestiona con las credenciales del cliente (Basic).
// ---------------------------------------------------------------------------

export interface PolarWebhook {
  id: string;
  url: string;
  events: string[];
  active: boolean;
}

const basic = (config: Pick<PolarConfig, "clientId" | "clientSecret">) => ({
  Authorization: `Basic ${btoa(`${config.clientId}:${config.clientSecret}`)}`,
  Accept: "application/json",
});

const unwrap = (body: unknown) => (body && typeof body === "object" && "data" in body ? (body as { data: unknown }).data : body);

/** Crea el webhook. Polar manda antes un PING a la URL, que tiene que responder 200. */
export async function createWebhook(fetcher: Fetch, config: Pick<PolarConfig, "clientId" | "clientSecret">, url: string) {
  const res = await fetcher(`${POLAR_API}/webhooks`, {
    method: "POST",
    headers: { ...basic(config), "Content-Type": "application/json" },
    body: JSON.stringify({ events: ["EXERCISE"], url }),
  });
  if (!res.ok) throw new PolarError(`create webhook failed (${res.status})`, res.status);
  const data = unwrap(await res.json()) as Record<string, unknown>;
  const secret = data.signature_secret_key;
  if (typeof secret !== "string" || data.id == null) throw new PolarError("webhook response without signature_secret_key", 502);
  return { id: String(data.id), secret };
}

export async function listWebhooks(fetcher: Fetch, config: Pick<PolarConfig, "clientId" | "clientSecret">): Promise<PolarWebhook[]> {
  const res = await fetcher(`${POLAR_API}/webhooks`, { headers: basic(config) });
  if (res.status === 204 || res.status === 404) return [];
  if (!res.ok) throw new PolarError(`list webhooks failed (${res.status})`, res.status);
  const data = unwrap(await res.json());
  const list = Array.isArray(data) ? data : data ? [data] : [];
  return (list as Record<string, unknown>[]).map((w) => ({
    id: String(w.id),
    url: String(w.url ?? ""),
    events: Array.isArray(w.events) ? w.events.map(String) : [],
    active: w.active !== false,
  }));
}

export async function deleteWebhook(fetcher: Fetch, config: Pick<PolarConfig, "clientId" | "clientSecret">, id: string) {
  const res = await fetcher(`${POLAR_API}/webhooks/${encodeURIComponent(id)}`, { method: "DELETE", headers: basic(config) });
  if (!res.ok && res.status !== 404) throw new PolarError(`delete webhook failed (${res.status})`, res.status);
}

/** Polar desactiva el webhook si la URL falla durante días; esto lo vuelve a activar. */
export async function activateWebhook(fetcher: Fetch, config: Pick<PolarConfig, "clientId" | "clientSecret">) {
  const res = await fetcher(`${POLAR_API}/webhooks/activate`, { method: "POST", headers: basic(config) });
  if (!res.ok) throw new PolarError(`activate webhook failed (${res.status})`, res.status);
}

/** Firma de Polar (`Polar-Webhook-Signature`): HMAC-SHA256 del cuerpo con la clave del webhook, en hex. */
export async function webhookSignature(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body)));
  return [...mac].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function verifyWebhookSignature(secret: string, body: string, signature: string | undefined): Promise<boolean> {
  if (!signature) return false;
  const expected = await webhookSignature(secret, body);
  const given = signature.trim().toLowerCase();
  if (given.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ given.charCodeAt(i);
  return diff === 0;
}

/** El entreno en FIT (incluye la ruta GPS si la tiene). */
export async function exerciseFit(fetcher: Fetch, token: string, id: string): Promise<ArrayBuffer> {
  const res = await fetcher(`${POLAR_API}/exercises/${encodeURIComponent(id)}/fit`, {
    headers: { ...auth(token), Accept: "*/*" },
  });
  if (!res.ok) throw new PolarError(`fit failed (${res.status})`, res.status);
  return res.arrayBuffer();
}
