import type { Db, DbEnv } from "./db/client";
import type { AppleIdentity } from "./auth/apple";

export interface Env extends DbEnv {
  /** Secreto HMAC para los JWT de sesión propios. */
  JWT_SECRET: string;
  /** Bundle ID de la app (audiencia del token de Sign in with Apple). */
  APPLE_BUNDLE_ID: string;
  /** Clave AES (base64, 32 bytes) para cifrar tokens de proveedores. */
  TOKEN_ENCRYPTION_KEY: string;
  POLAR_CLIENT_ID?: string;
  POLAR_CLIENT_SECRET?: string;
  /** Opcional: si no, `<origen de la API>/v1/providers/polar/callback` (tiene que coincidir con el registrado en Polar). */
  POLAR_REDIRECT_URI?: string;
  /** URL pública de la API (para registrar el webhook de Polar desde el cron). */
  PUBLIC_API_URL?: string;
  /** Clave de APNs (.p8, contenido PEM o solo base64), su Key ID y el Team ID. Sin ellas no hay push. */
  APNS_KEY?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  /** Token público de Mapbox para la web (pk.…, restringido a su URL). Lo da `GET /v1/config`. */
  MAPBOX_WEB_TOKEN?: string;
}

/** Dependencias inyectables (en tests se sustituyen por una BD en memoria y un verificador falso). */
export interface Deps {
  getDb: (env: Env) => Db;
  verifyAppleToken: (identityToken: string, env: Env, nonce?: string) => Promise<AppleIdentity>;
  /** `fetch` para las APIs de terceros (Polar); en tests, uno falso. */
  fetch?: typeof fetch;
}

export type AppBindings = {
  Bindings: Env;
  Variables: { db: Db; deps: Deps; userId: string; push: import("./services/push").Pusher };
};
