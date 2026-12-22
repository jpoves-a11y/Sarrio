import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { Layers } from "lucide-react";
import { tuneMapbox, applyMountainLook, mapboxgl, mapboxToken, type LookOptions } from "./mapbox";
import { installPivotOrbit } from "./orbit";
import { MAP_LOOK_TITLES, mapLook, STYLE_URLS, useMapLook, type MapLookKind, type MapLookState } from "./mapLook";

export interface TerrainMapProps {
  /** Se llama una vez por mapa, con el estilo y el relieve ya cargados (otra vez si cambia el aspecto). */
  onReady?: (map: mapboxgl.Map) => void;
  center?: [number, number];
  zoom?: number;
  pitch?: number;
  bearing?: number;
  projection?: "globe" | "mercator";
  interactive?: boolean;
  look?: Omit<LookOptions, "look">;
  /** Siempre satélite (fondos, globo), sin seguir el aspecto elegido. */
  fixedSatellite?: boolean;
  /** Enseña el selector de aspecto (satélite, topográfico, relieve, curvas y senderos). */
  lookControl?: boolean;
  /** Para el vídeo: conservar el último fotograma dibujado. */
  preserveDrawingBuffer?: boolean;
  className?: string;
  style?: CSSProperties;
  /** Sin token, no enseñar el aviso (fondos decorativos). */
  quiet?: boolean;
  children?: ReactNode;
}

/**
 * Mapa de Mapbox con relieve 3D: el protagonista de la web, como en la app. Sigue el aspecto
 * elegido (`mapLook`); al cambiarlo se rehace el mapa y vuelve a llamar a `onReady`.
 * Sin token (en local sin configurar) enseña un aviso en su lugar.
 */
export function TerrainMap(props: TerrainMapProps) {
  const chosen = useMapLook();
  const look: MapLookState = props.fixedSatellite ? { kind: "satellite", contours: false, trails: false } : chosen;
  const key = `${look.kind}-${look.contours}-${look.trails}`;
  return <TerrainMapInner key={key} {...props} lookState={look} />;
}

function TerrainMapInner({
  onReady,
  center = [0.3, 42.6],
  zoom = 9,
  pitch = 60,
  bearing = -20,
  projection = "mercator",
  interactive = true,
  look,
  lookState,
  lookControl = false,
  preserveDrawingBuffer = false,
  className = "",
  style,
  quiet = false,
  children,
}: TerrainMapProps & { lookState: MapLookState }) {
  const container = useRef<HTMLDivElement>(null);
  const ready = useRef(onReady);
  ready.current = onReady;
  const [missing, setMissing] = useState(false);

  useEffect(() => {
    let map: mapboxgl.Map | null = null;
    let uninstallOrbit: (() => void) | null = null;
    let cancelled = false;
    mapboxToken().then((token) => {
      if (cancelled || !container.current) return;
      if (!token) {
        setMissing(true);
        return;
      }
      mapboxgl.accessToken = token;
      map = new mapboxgl.Map({
        container: container.current,
        style: STYLE_URLS[lookState.kind],
        center,
        zoom,
        pitch,
        bearing,
        projection,
        interactive,
        attributionControl: true,
        antialias: true,
        preserveDrawingBuffer,
        cooperativeGestures: false,
        // Más teselas en memoria que las de serie: volver a una vista no vuelve a cargarla
        minTileCacheSize: 120,
      });
      tuneMapbox(map);
      if (interactive) {
        map.addControl(new mapboxgl.NavigationControl({ visualizePitch: true }), "top-right");
        // Ctrl + arrastrar, el botón derecho o dos dedos: orbitar alrededor del punto que tocas
        uninstallOrbit = installPivotOrbit(map);
      }
      if (import.meta.env.DEV) ((globalThis as { __sarrioMaps?: mapboxgl.Map[] }).__sarrioMaps ??= []).push(map);
      map.on("style.load", () => {
        if (!map) return;
        applyMountainLook(map, { ...look, look: lookState });
        ready.current?.(map);
      });
    });
    return () => {
      cancelled = true;
      uninstallOrbit?.();
      map?.remove();
    };
    // El mapa se crea una vez (por aspecto); los cambios van por `onReady`
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  return (
    <div className={`map ${className}`} style={style}>
      <div ref={container} style={{ position: "absolute", inset: 0 }} />
      {missing && !quiet && <div className="map-missing">El mapa 3D necesita el token de Mapbox de la web (MAPBOX_WEB_TOKEN).</div>}
      {lookControl && !missing && <MapLookControl />}
      {children}
    </div>
  );
}

/** El selector del aspecto del mapa, flotando en una esquina. */
export function MapLookControl() {
  const look = useMapLook();
  const [open, setOpen] = useState(false);
  return (
    <div className="look-control">
      <button className="look-button" onClick={() => setOpen((o) => !o)} aria-expanded={open} aria-label="Aspecto del mapa">
        <Layers size={16} strokeWidth={1.8} /> {MAP_LOOK_TITLES[look.kind]}
      </button>
      {open && (
        <div className="look-menu card floating appear">
          {(Object.keys(MAP_LOOK_TITLES) as MapLookKind[]).map((k) => (
            <button key={k} className={look.kind === k ? "on" : ""} onClick={() => mapLook.set({ kind: k })}>
              {MAP_LOOK_TITLES[k]}
            </button>
          ))}
          <div className="divider" style={{ margin: "6px 0" }} />
          <label>
            <input type="checkbox" checked={look.contours} onChange={(e) => mapLook.set({ contours: e.target.checked })} /> Curvas de nivel
          </label>
          <label>
            <input type="checkbox" checked={look.trails} onChange={(e) => mapLook.set({ trails: e.target.checked })} /> Senderos
          </label>
        </div>
      )}
    </div>
  );
}
