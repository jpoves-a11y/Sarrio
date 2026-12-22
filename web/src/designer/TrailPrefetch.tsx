import { useEffect } from "react";
import { geohash } from "../kit/geo";
import { prefetchTrails } from "./client";

/**
 * A los 3 s mirando un pico (su ficha o el Globo), sus senderos y su relieve se piden en segundo
 * plano: al pulsar «Diseñar una ruta» normalmente ya están.
 */
export function TrailPrefetch({ point }: { point: { lat: number; lon: number } }) {
  useEffect(() => {
    const t = setTimeout(() => prefetchTrails(point, geohash(point.lat, point.lon, 5)), 3000);
    return () => clearTimeout(t);
  }, [point.lat, point.lon]); // eslint-disable-line react-hooks/exhaustive-deps
  return null;
}
