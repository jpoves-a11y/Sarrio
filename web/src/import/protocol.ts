import type { Ascent, NewBadge } from "../api/types";
import type { SportType } from "../kit/types";

/** Mensajes entre la página y el Web Worker que importa. */
export type ImportInput =
  | { kind: "zip"; file: File }
  | { kind: "files"; files: { path: string; file: File }[] };

export type ToWorker = { type: "start"; input: ImportInput; token: string } | { type: "cancel" };

export type ItemStatus =
  /** Subida ahora. */
  | "new"
  /** Ya estaba en Sarrio (desde el iPhone, Apple Health, Polar o una importación anterior). */
  | "existing"
  /** No es de montaña (carrera llana, bici, caminata): no se sube, como en la app. */
  | "notMountain"
  /** Sin GPS, dañada o el servidor no la acepta. */
  | "failed";

export interface ItemResult {
  index: number;
  title: string;
  sport: SportType | null;
  date: number | null;
  status: ItemStatus;
  activityId?: string;
  ascents: Ascent[];
  newBadges: NewBadge[];
}

export type FromWorker =
  | { type: "reading" }
  | { type: "begin"; total: number; isExport: boolean }
  | { type: "current"; index: number; title: string }
  | { type: "item"; result: ItemResult }
  | { type: "done"; cancelled: boolean }
  | { type: "error"; kind: "notExport" | "notZip" | "offline" | "unauthorized" | "other"; message: string };
