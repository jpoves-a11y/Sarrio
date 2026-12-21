import { session } from "../auth/session";

/** Error de la API con su estado HTTP y el código de `{ error }`. */
export class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly code: string | null,
  ) {
    super(describe(status, code));
  }
}

/** Los mismos mensajes que la app (`APIClient.swift`). */
function describe(status: number, code: string | null): string {
  const byCode: Record<string, string> = {
    username_taken: "Ese nombre de usuario ya está cogido.",
    username_reserved: "Ese nombre de usuario no está disponible.",
    username_locked: "Tu nombre de usuario ya no se puede cambiar.",
    invalid_username: "El usuario debe tener entre 3 y 20 caracteres: letras, números, punto o guion bajo.",
    invalid_display_name: "El nombre no puede estar vacío.",
    invalid_bio: "La bio puede tener como máximo 280 caracteres.",
    invalid_city: "La ciudad puede tener como máximo 60 caracteres.",
    invalid_avatar_size: "La foto es demasiado grande.",
    invalid_avatar_format: "La foto tiene que ser JPEG.",
    invalid_track: "La ruta del archivo no es válida.",
  };
  if (code && byCode[code]) return byCode[code];
  if (status === 0) return "Sin conexión. Comprueba tu red e inténtalo de nuevo.";
  if (status === 401) return "Tu sesión ha caducado. Vuelve a entrar.";
  if (status === 404) return "No se ha encontrado.";
  if (status === 413) return "La actividad es demasiado grande.";
  return `Error del servidor (${status}${code ? `: ${code}` : ""}).`;
}

type Body = unknown;

async function request<T>(method: string, path: string, body?: Body, init: { raw?: BodyInit; contentType?: string } = {}): Promise<T> {
  const headers: Record<string, string> = {};
  const token = session.token();
  if (token) headers.Authorization = `Bearer ${token}`;
  let payload: BodyInit | undefined = init.raw;
  if (body !== undefined) {
    headers["Content-Type"] = "application/json";
    payload = JSON.stringify(body);
  } else if (init.contentType) {
    headers["Content-Type"] = init.contentType;
  }
  let res: Response;
  try {
    res = await fetch(path, { method, headers, body: payload });
  } catch {
    throw new ApiError(0, "offline");
  }
  if (res.status === 401 && token) session.signOut();
  if (!res.ok) {
    const err = (await res.json().catch(() => null)) as { error?: string } | null;
    throw new ApiError(res.status, err?.error ?? null);
  }
  if (res.status === 204) return undefined as T;
  const text = await res.text();
  return (text ? JSON.parse(text) : undefined) as T;
}

/** Respuesta con su estado (para los 202 del acceso web). */
export async function requestWithStatus<T>(method: string, path: string, body?: Body): Promise<{ status: number; data: T | null }> {
  let res: Response;
  try {
    res = await fetch(path, {
      method,
      headers: body === undefined ? {} : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch {
    throw new ApiError(0, "offline");
  }
  const data = (await res.json().catch(() => null)) as T | null;
  return { status: res.status, data };
}

export const http = {
  get: <T>(path: string) => request<T>("GET", path),
  post: <T>(path: string, body: Body = {}) => request<T>("POST", path, body),
  patch: <T>(path: string, body: Body) => request<T>("PATCH", path, body),
  put: <T>(path: string, body: Body) => request<T>("PUT", path, body),
  delete: (path: string) => request<void>("DELETE", path),
  putRaw: <T>(path: string, raw: BodyInit, contentType: string) => request<T>("PUT", path, undefined, { raw, contentType }),
};

export const enc = encodeURIComponent;
