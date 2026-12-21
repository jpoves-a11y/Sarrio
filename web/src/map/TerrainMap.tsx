import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { applyMountainLook, mapboxgl, mapboxToken, SATELLITE_STYLE, type LookOptions } from "./mapbox";

export interface TerrainMapProps {
  /** Se llama una vez, con el estilo y el relieve ya cargados. */
  onReady?: (map: mapboxgl.Map) => void;
  center?: [number, number];
  zoom?: number;
  pitch?: number;
  bearing?: number;
  projection?: "globe" | "mercator";
  interactive?: boolean;
  look?: LookOptions;
  className?: string;
  style?: CSSProperties;
  /** Sin token, no enseñar el aviso (fondos decorativos). */
  quiet?: boolean;
  children?: ReactNode;
}

/**
 * Mapa de Mapbox en satélite con relieve 3D: el protagonista de la web, como en la app.
 * Sin token (en local sin configurar) enseña un aviso en su lugar.
 */
export function TerrainMap({
  onReady,
  center = [0.3, 42.6],
  zoom = 9,
  pitch = 60,
  bearing = -20,
  projection = "mercator",
  interactive = true,
  look,
  className = "",
  style,
  quiet = false,
  children,
}: TerrainMapProps) {
  const container = useRef<HTMLDivElement>(null);
  const ready = useRef(onReady);
  ready.current = onReady;
  const [missing, setMissing] = useState(false);

  useEffect(() => {
    let map: mapboxgl.Map | null = null;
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
        style: SATELLITE_STYLE,
        center,
        zoom,
        pitch,
        bearing,
        projection,
        interactive,
        attributionControl: true,
        antialias: true,
        cooperativeGestures: false,
      });
      if (interactive) map.addControl(new mapboxgl.NavigationControl({ visualizePitch: true }), "top-right");
      map.on("style.load", () => {
        if (!map) return;
        applyMountainLook(map, look);
        ready.current?.(map);
      });
    });
    return () => {
      cancelled = true;
      map?.remove();
    };
    // El mapa se crea una vez; los cambios van por `onReady`
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  return (
    <div className={`map ${className}`} style={style}>
      <div ref={container} style={{ position: "absolute", inset: 0 }} />
      {missing && !quiet && <div className="map-missing">El mapa 3D necesita el token de Mapbox de la web (MAPBOX_WEB_TOKEN).</div>}
      {children}
    </div>
  );
}
