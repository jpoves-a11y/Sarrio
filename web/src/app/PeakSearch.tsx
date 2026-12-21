import { useEffect, useRef, useState } from "react";
import { MountainSnow, Search } from "lucide-react";
import { api } from "../api/api";
import type { PeakRef } from "../api/types";
import { fmtMeters } from "../lib/format";

const IS_MAC = typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);

/**
 * Buscar cualquier pico por su nombre (`GET /v1/peaks/search`, los más altos primero), dentro del
 * Globo como en la app. ⌘K o Ctrl+K lleva al Globo con el buscador abierto (`Shell`).
 */
/** ¿Es ⌘K / Ctrl+K? */
export const isSearchShortcut = (e: KeyboardEvent) => (e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k";

export function PeakSearch({ onPick, focusKey }: { onPick: (peak: PeakRef) => void; focusKey?: unknown }) {
  const input = useRef<HTMLInputElement>(null);
  const [q, setQ] = useState("");
  const [results, setResults] = useState<PeakRef[]>([]);
  const [active, setActive] = useState(0);
  const [open, setOpen] = useState(false);

  // Al llegar con ⌘K (o pedirlo de nuevo), el cursor en el buscador
  useEffect(() => {
    if (focusKey == null) return;
    input.current?.focus();
    input.current?.select();
  }, [focusKey]);

  useEffect(() => {
    const query = q.trim();
    if (query.length < 2) {
      setResults([]);
      return;
    }
    let alive = true;
    const t = setTimeout(() => {
      api.searchPeaks(query, 8).then(
        (r) => {
          if (!alive) return;
          setResults(r);
          setActive(0);
        },
        () => undefined,
      );
    }, 180);
    return () => {
      alive = false;
      clearTimeout(t);
    };
  }, [q]);

  const go = (peak: PeakRef) => {
    setOpen(false);
    setQ("");
    input.current?.blur();
    onPick(peak);
  };

  return (
    <div className="peak-search">
      <div className="search-box">
        <Search size={15} />
        <input
          ref={input}
          className="input"
          placeholder="Buscar un pico"
          value={q}
          onChange={(e) => {
            setQ(e.target.value);
            setOpen(true);
          }}
          onFocus={() => setOpen(true)}
          onBlur={() => setTimeout(() => setOpen(false), 150)}
          onKeyDown={(e) => {
            if (e.key === "ArrowDown") setActive((a) => Math.min(results.length - 1, a + 1));
            else if (e.key === "ArrowUp") setActive((a) => Math.max(0, a - 1));
            else if (e.key === "Enter" && results[active]) go(results[active]!);
            else if (e.key === "Escape") input.current?.blur();
          }}
          aria-label="Buscar un pico"
        />
        <kbd>{IS_MAC ? "⌘K" : "Ctrl K"}</kbd>
      </div>
      {open && results.length > 0 && (
        <div className="search-results card floating" role="listbox">
          {results.map((p, i) => (
            <button key={p.id} role="option" aria-selected={i === active} className={i === active ? "on" : ""} onMouseDown={() => go(p)} onMouseEnter={() => setActive(i)}>
              <MountainSnow size={15} strokeWidth={1.6} className="accent" />
              <span className="grow">
                <b>{p.nameEs ?? p.name}</b>
                {p.range && <small>{p.range}</small>}
              </span>
              {p.ele != null && <span className="num muted">{fmtMeters(p.ele)} m</span>}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
