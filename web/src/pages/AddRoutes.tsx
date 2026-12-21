import { useRef, useState, type DragEvent } from "react";
import { Link } from "react-router";
import { ArrowUpRight, Check, FileArchive, FileUp, FolderOpen, Lock, Mail, MountainSnow, PenLine, Route, UserRound } from "lucide-react";
import { PageHead, SectionHeader, stagger } from "../design/components";
import { fmtDateShort, fmtInt, fmtMeters, plural } from "../lib/format";
import { sportTitle } from "../kit/sport";
import { importStore, summarize, useImport } from "../import/importStore";
import type { ImportInput } from "../import/protocol";
import { BadgeMedal } from "./badges";

/** La página de Strava para pedir el archivo («Descargar o eliminar tu cuenta»). */
const STRAVA_DOWNLOAD_URL = "https://www.strava.com/athlete/delete_your_account";

const isTrackFile = (name: string) => /\.(gpx|fit|tcx)(\.gz)?$/i.test(name) || /(^|\/)activities\.csv$/i.test(name);

/** Lo soltado en la página: un ZIP, una carpeta o archivos sueltos. */
async function fromDrop(e: DragEvent): Promise<{ input: ImportInput; label: string } | null> {
  const items = [...e.dataTransfer.items].filter((i) => i.kind === "file");
  const entries = items.map((i) => i.webkitGetAsEntry?.()).filter((x): x is FileSystemEntry => !!x);
  // Un ZIP
  const files = [...e.dataTransfer.files];
  if (files.length === 1 && /\.zip$/i.test(files[0]!.name)) return { input: { kind: "zip", file: files[0]! }, label: files[0]!.name };
  // Carpetas y archivos: se recorren las carpetas
  const out: { path: string; file: File }[] = [];
  const walk = async (entry: FileSystemEntry, prefix: string): Promise<void> => {
    if (entry.isFile) {
      const file = await new Promise<File>((res, rej) => (entry as FileSystemFileEntry).file(res, rej));
      if (isTrackFile(prefix + file.name)) out.push({ path: prefix + file.name, file });
    } else if (entry.isDirectory) {
      const reader = (entry as FileSystemDirectoryEntry).createReader();
      for (;;) {
        const batch = await new Promise<FileSystemEntry[]>((res, rej) => reader.readEntries(res, rej));
        if (!batch.length) break;
        for (const child of batch) await walk(child, `${prefix}${entry.name}/`);
      }
    }
  };
  if (entries.length) for (const entry of entries) await walk(entry, "");
  else for (const f of files) if (isTrackFile(f.name)) out.push({ path: f.name, file: f });
  if (!out.length) return null;
  const label = entries.length === 1 && entries[0]!.isDirectory ? entries[0]!.name : plural(out.length, "archivo", "archivos");
  return { input: { kind: "files", files: out }, label };
}

export function AddRoutes() {
  const state = useImport();
  const [dragging, setDragging] = useState(false);
  const [hint, setHint] = useState<string | null>(null);
  const zipInput = useRef<HTMLInputElement>(null);
  const filesInput = useRef<HTMLInputElement>(null);
  const folderInput = useRef<HTMLInputElement>(null);
  const busy = state.phase === "reading" || state.phase === "running";

  const begin = (input: ImportInput, label: string) => {
    setHint(null);
    importStore.start(input, label);
  };

  const onDrop = async (e: DragEvent) => {
    e.preventDefault();
    setDragging(false);
    if (busy) return;
    const picked = await fromDrop(e);
    if (picked) begin(picked.input, picked.label);
    else setHint("Suelta el ZIP de Strava, su carpeta o archivos GPX, FIT o TCX.");
  };

  const onPick = (list: FileList | null, folder = false) => {
    const files = [...(list ?? [])];
    if (!files.length) return;
    if (files.length === 1 && /\.zip$/i.test(files[0]!.name)) return begin({ kind: "zip", file: files[0]! }, files[0]!.name);
    const picked = files
      .map((file) => ({ path: (folder && file.webkitRelativePath) || file.name, file }))
      .filter((f) => isTrackFile(f.path));
    if (!picked.length) return setHint("Ahí no hay archivos GPX, FIT ni TCX.");
    const label = folder ? (files[0]!.webkitRelativePath.split("/")[0] ?? "carpeta") : plural(picked.length, "archivo", "archivos");
    begin({ kind: "files", files: picked }, label);
  };

  return (
    <div className="page">
      <PageHead title="Añadir rutas" sub="Trae tu historial de Strava o sube archivos GPX, FIT y TCX desde el ordenador." />

      <div className="add-grid">
        <section>
          <SectionHeader title="Tu historial de Strava" />
          <ol className="steps">
            <li className="appear" style={stagger(1)}>
              <span className="n num">1</span>
              <div>
                En <b>strava.com</b>, entra en <b>Ajustes › Mi cuenta › Descargar o eliminar tu cuenta</b> y pide tu archivo.
                <a className="link" href={STRAVA_DOWNLOAD_URL} target="_blank" rel="noreferrer">
                  Abrir Strava <ArrowUpRight size={14} />
                </a>
              </div>
              <UserRound className="icon" strokeWidth={1.4} />
            </li>
            <li className="appear" style={stagger(2)}>
              <span className="n num">2</span>
              <div>Strava te envía un correo con el enlace al ZIP. Puede tardar unas horas.</div>
              <Mail className="icon" strokeWidth={1.4} />
            </li>
            <li className="appear" style={stagger(3)}>
              <span className="n num">3</span>
              <div>Descárgalo y suéltalo aquí. No hace falta descomprimirlo.</div>
              <FileArchive className="icon" strokeWidth={1.4} />
            </li>
          </ol>
          <p className="privacy">
            <Lock size={15} strokeWidth={1.6} />
            <span>
              El ZIP no sale de tu ordenador: Sarrio lo lee aquí y solo sube tus salidas de montaña (senderismo, trail, alpinismo, raquetas, esquí de montaña y escalada), con sus cumbres.
            </span>
          </p>
        </section>

        <section>
          {state.phase === "idle" || state.phase === "error" ? (
            <>
            <div
              className={`dropzone ${dragging ? "over" : ""}`}
              onDragOver={(e) => {
                e.preventDefault();
                setDragging(true);
              }}
              onDragLeave={() => setDragging(false)}
              onDrop={onDrop}
            >
              <FileUp className="big" strokeWidth={1.2} />
              <h3>Suelta aquí el ZIP de Strava</h3>
              <p className="muted">o su carpeta ya descomprimida, o archivos GPX, FIT y TCX de cualquier app.</p>
              <div className="pick">
                <button className="btn primary" onClick={() => zipInput.current?.click()}>
                  <FileArchive /> Elegir el ZIP
                </button>
                <button className="btn secondary" onClick={() => filesInput.current?.click()}>
                  <FileUp /> Archivos
                </button>
                <button className="btn secondary" onClick={() => folderInput.current?.click()}>
                  <FolderOpen /> Carpeta
                </button>
              </div>
              {(hint || state.error) && <div className="error-box">{hint ?? state.error!.message} {state.error?.kind === "offline" && "Vuelve a elegir el archivo para seguir: lo ya subido no se repite."}</div>}
              <input ref={zipInput} type="file" accept=".zip,application/zip" hidden onChange={(e) => onPick(e.target.files)} />
              <input ref={filesInput} type="file" multiple accept=".gpx,.fit,.tcx,.gz" hidden onChange={(e) => onPick(e.target.files)} />
              <input
                ref={folderInput}
                type="file"
                hidden
                webkitdirectory=""
                onChange={(e) => onPick(e.target.files, true)}
              />
            </div>
            <PlannedDrop onFiles={(files) => begin({ kind: "files", files, intent: "planned" }, plural(files.length, "ruta para hacer", "rutas para hacer"))} />
            <Link to="/disenar" className="planned-drop design-link pressable">
              <PenLine size={22} strokeWidth={1.4} className="accent" />
              <div className="grow">
                <b>Diseña tu ruta</b>
                <p className="muted">Elige adónde vas y te proponemos rutas por los senderos de OpenStreetMap, con su tiempo, su terreno y sus avisos. Las editas a tu gusto.</p>
              </div>
              <span className="btn secondary small">Diseñar</span>
            </Link>
            </>
          ) : (
            <ImportProgress />
          )}
        </section>
      </div>
    </div>
  );
}

function ImportProgress() {
  const s = useImport();
  const sum = summarize(s.items);
  const running = s.phase === "reading" || s.phase === "running";
  const fraction = s.total ? s.processed / s.total : 0;
  const elapsed = s.startedAt ? (Date.now() - s.startedAt) / 1000 : 0;
  const remaining = s.processed > 3 && running ? (elapsed / s.processed) * (s.total - s.processed) : null;

  return (
    <div className="import card boxed appear">
      <div className="import-head">
        <div>
          <div className="muted" style={{ fontSize: 13 }}>{s.label}</div>
          {running ? (
            <h3>{s.phase === "reading" ? "Leyendo el archivo…" : "Importando tus salidas"}</h3>
          ) : (
            <h3>{s.cancelled ? "Importación parada" : "Importación terminada"}</h3>
          )}
        </div>
        {running && s.phase === "running" && (
          <button className="btn ghost small" onClick={() => importStore.cancel()}>
            Parar
          </button>
        )}
      </div>

      <div className="progress" aria-hidden>
        <div className="bar" style={{ width: `${(running ? fraction : 1) * 100}%` }} />
      </div>
      <div className="progress-meta muted num">
        <span>
          {fmtInt(s.processed)} de {fmtInt(s.total)}
        </span>
        <span>{remaining != null ? `quedan unos ${Math.max(1, Math.round(remaining / 60))} min` : running ? "" : "listo"}</span>
      </div>
      {running && s.current && <p className="current">{s.current}</p>}

      <div className="import-stats">
        <div className="stat">
          <div className="label">Salidas nuevas</div>
          <div className="value accent">{fmtInt(sum.created)}</div>
        </div>
        <div className="stat">
          <div className="label">Cimas</div>
          <div className="value">{fmtInt(sum.ascents)}</div>
        </div>
        <div className="stat">
          <div className="label">Ya estaban</div>
          <div className="value">{fmtInt(sum.existing)}</div>
        </div>
        {sum.planned > 0 ? (
          <div className="stat">
            <div className="label">Por hacer</div>
            <div className="value">{fmtInt(sum.planned)}</div>
          </div>
        ) : (
          <div className="stat">
            <div className="label">No de montaña</div>
            <div className="value">{fmtInt(sum.notMountain)}</div>
          </div>
        )}
      </div>

      {sum.peaks.length > 0 && (
        <>
          <SectionHeader title={plural(sum.peaks.length, "cima distinta", "cimas distintas")} />
          <div className="peak-chips">
            {sum.peaks.slice(0, 60).map(({ peak, count }, i) => (
              <Link key={peak.id} to={`/pico/${peak.id}`} className="peak-chip appear" style={stagger(i)}>
                <MountainSnow size={14} strokeWidth={1.6} />
                <b>{peak.nameEs ?? peak.name}</b>
                {peak.ele != null && <span className="muted num">{fmtMeters(peak.ele)} m</span>}
                {count > 1 && <span className="chip accent num">×{count}</span>}
              </Link>
            ))}
          </div>
        </>
      )}

      {sum.badges.length > 0 && (
        <>
          <SectionHeader title="Emblemas nuevos" />
          <div className="badge-row">
            {sum.badges.map((b) => (
              <div key={b.id} className="badge-mini" title={b.description}>
                <BadgeMedal badge={b} size={56} earned />
                <span>{b.name}</span>
              </div>
            ))}
          </div>
        </>
      )}

      {!running && (
        <>
          {sum.failed > 0 && <p className="muted" style={{ marginTop: 16, fontSize: 13 }}>{plural(sum.failed, "actividad sin GPS o dañada se ha saltado", "actividades sin GPS o dañadas se han saltado")}.</p>}
          <div className="import-actions">
            <Link to="/cumbres" className="btn primary">
              <Check /> Ver mis cumbres
            </Link>
            {sum.planned > 0 && (
              <Link to="/cumbres?ver=por-hacer" className="btn secondary">
                Ver Por hacer
              </Link>
            )}
            <button className="btn secondary" onClick={() => importStore.reset()}>
              Importar otro
            </button>
          </div>
        </>
      )}

      {s.items.length > 0 && (
        <details className="import-log">
          <summary>Detalle de cada actividad</summary>
          <div className="list">
            {[...s.items].reverse().slice(0, 300).map((item) => (
              <div className="row-item" key={item.index}>
                <div className="grow">
                  <div className="title">{item.title}</div>
                  <div className="meta">
                    {[item.sport ? sportTitle(item.sport) : null, item.date ? fmtDateShort(item.date) : null, item.ascents.length ? plural(item.ascents.length, "cima", "cimas") : null]
                      .filter(Boolean)
                      .join(" · ")}
                  </div>
                </div>
                <span className={`chip ${item.status === "new" ? "accent" : ""}`}>{STATUS[item.status]}</span>
              </div>
            ))}
          </div>
        </details>
      )}
    </div>
  );
}

const STATUS = { new: "Nueva", existing: "Ya estaba", notMountain: "No es de montaña", failed: "Sin ruta", planned: "Por hacer" } as const;

/**
 * Rutas para hacer (GPX de Wikiloc, Komoot, un planificador…): van a Por hacer, con su tiempo MIDE
 * y las cimas por las que pasan.
 */
function PlannedDrop({ onFiles }: { onFiles: (files: { path: string; file: File }[]) => void }) {
  const input = useRef<HTMLInputElement>(null);
  const [over, setOver] = useState(false);
  const pick = (list: File[]) => {
    const files = list.filter((f) => isTrackFile(f.name)).map((file) => ({ path: file.name, file }));
    if (files.length) onFiles(files);
  };
  return (
    <div
      className={`planned-drop ${over ? "over" : ""}`}
      onDragOver={(e) => {
        e.preventDefault();
        setOver(true);
      }}
      onDragLeave={() => setOver(false)}
      onDrop={(e) => {
        e.preventDefault();
        setOver(false);
        pick([...e.dataTransfer.files]);
      }}
    >
      <Route size={22} strokeWidth={1.4} className="accent" />
      <div className="grow">
        <b>¿Rutas para hacer?</b>
        <p className="muted">Suelta aquí GPX de Wikiloc, Komoot u otra app y se guardan en Por hacer, con su tiempo y sus cimas.</p>
      </div>
      <button className="btn secondary small" onClick={() => input.current?.click()}>
        Elegir
      </button>
      <input ref={input} type="file" multiple accept=".gpx,.fit,.tcx" hidden onChange={(e) => pick([...(e.target.files ?? [])])} />
    </div>
  );
}
