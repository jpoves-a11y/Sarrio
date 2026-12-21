import { useSyncExternalStore } from "react";
import type { Me } from "../api/types";

const TOKEN_KEY = "sarrio.session";
const ME_KEY = "sarrio.me";

/**
 * Sesión de la web: el JWT que da el iPhone al aprobar el acceso (30 días) y el usuario.
 * Se guarda en `localStorage`; un 401 de la API la cierra.
 */
type State = { token: string | null; me: Me | null };

let state: State = read();
const listeners = new Set<() => void>();

function read(): State {
  try {
    const token = localStorage.getItem(TOKEN_KEY);
    const me = localStorage.getItem(ME_KEY);
    return { token, me: token && me ? (JSON.parse(me) as Me) : null };
  } catch {
    return { token: null, me: null };
  }
}

function set(next: State) {
  state = next;
  try {
    if (next.token) localStorage.setItem(TOKEN_KEY, next.token);
    else localStorage.removeItem(TOKEN_KEY);
    if (next.me) localStorage.setItem(ME_KEY, JSON.stringify(next.me));
    else localStorage.removeItem(ME_KEY);
  } catch {
    // Navegación privada sin almacenamiento: la sesión dura lo que la pestaña
  }
  listeners.forEach((l) => l());
}

// Otra pestaña ha entrado o salido
if (typeof window !== "undefined") {
  window.addEventListener("storage", (e) => {
    if (e.key === TOKEN_KEY || e.key === ME_KEY) {
      state = read();
      listeners.forEach((l) => l());
    }
  });
}

export const session = {
  token: () => state.token,
  me: () => state.me,
  signIn: (token: string, me: Me) => set({ token, me }),
  updateMe: (me: Me) => set({ ...state, me }),
  signOut: () => set({ token: null, me: null }),
  subscribe(listener: () => void) {
    listeners.add(listener);
    return () => listeners.delete(listener);
  },
};

export function useSession(): State {
  return useSyncExternalStore(session.subscribe, () => state);
}
