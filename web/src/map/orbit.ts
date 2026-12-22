import { orbit, type Vec3 } from "../kit/orbit";
import { mapboxgl } from "./mapbox";

/**
 * Orbitar alrededor del punto que tocas (como Google Earth), en vez de alrededor del centro de la
 * pantalla como hace Mapbox:
 * - con el ratón, Ctrl + arrastrar (o el botón derecho): el centro del giro es el punto del relieve
 *   donde has pulsado; en horizontal cambia el rumbo y en vertical la inclinación;
 * - con dos dedos: el centro es el punto entre los dedos; girarlos cambia el rumbo, moverlos juntos
 *   arriba o abajo inclina y el pellizco acerca hacia ese punto.
 *
 * El punto se queda quieto en la pantalla: la cámara gira entera alrededor de él (`kit/orbit.ts`,
 * port de `PivotOrbit.swift`) con la cámara libre de Mapbox. Con el globo muy lejos (donde la cámara
 * libre no vale) se gira como siempre, alrededor del centro.
 */

/** Grados por píxel (como los gestos de Mapbox, algo más suaves). */
const BEARING_PER_PX = 0.5;
const PITCH_PER_PX = 0.4;

interface Pivot {
  merc: mapboxgl.MercatorCoordinate;
  point: { x: number; y: number };
}

/** El punto del relieve bajo un píxel, a la altura que se ve (con la exageración del relieve). */
function pivotAt(map: mapboxgl.Map, point: { x: number; y: number }): Pivot {
  const canvas = map.getCanvas();
  const inside = point.x >= 0 && point.y >= 0 && point.x <= canvas.clientWidth && point.y <= canvas.clientHeight;
  let lngLat = inside ? map.unproject([point.x, point.y]) : map.getCenter();
  // En el cielo (por encima del horizonte), el centro del mapa
  const back = map.project(lngLat);
  if (!Number.isFinite(back.x) || Math.hypot(back.x - point.x, back.y - point.y) > 4) lngLat = map.getCenter();
  const elevation = map.queryTerrainElevation(lngLat, { exaggerated: true }) ?? 0;
  return { merc: mapboxgl.MercatorCoordinate.fromLngLat(lngLat, elevation), point: map.project(lngLat) };
}

/** Lejos, con el globo (antes de pasar a plano, zoom 5): se gira alrededor del centro. */
const farGlobe = (map: mapboxgl.Map) => map.getProjection()?.name === "globe" && map.getZoom() < 6;

/** Acercar o alejar dentro de los límites de zoom del mapa (y sin pegarse al punto). */
function clampDolly(map: mapboxgl.Map, dolly: number): number {
  const zoom = map.getZoom() - Math.log2(dolly);
  if (zoom > map.getMaxZoom()) return 2 ** (map.getZoom() - map.getMaxZoom());
  if (zoom < map.getMinZoom()) return 2 ** (map.getZoom() - map.getMinZoom());
  return dolly;
}

/** Gira `dBearing` y `dPitch` alrededor del pivote (o del centro con el globo lejos). */
function turn(map: mapboxgl.Map, pivot: Pivot, dBearing: number, dPitch: number, dolly = 1) {
  dolly = clampDolly(map, dolly);
  if (!dBearing && !dPitch && dolly === 1) return;
  if (farGlobe(map)) {
    map.jumpTo({ bearing: map.getBearing() + dBearing, pitch: Math.max(0, Math.min(map.getMaxPitch(), map.getPitch() + dPitch)), zoom: map.getZoom() + Math.log2(1 / dolly) });
    return;
  }
  const camera = map.getFreeCameraOptions();
  const pos = camera.position;
  if (!pos) return;
  const p = pivot.merc;
  // Mercator: x al este, y al sur, z arriba (a esta escala, las tres en la misma unidad)
  let offset: Vec3 = [pos.x - p.x, -(pos.y - p.y), pos.z - p.z];
  // Sin pasar de 60 m del punto al acercar
  const near = p.meterInMercatorCoordinateUnits() * 60;
  const distance = Math.hypot(...offset);
  if (distance * dolly < near) dolly = Math.min(1, near / distance);
  offset = offset.map((v) => v * dolly) as Vec3;
  const next = orbit({ offset, bearing: map.getBearing(), pitch: map.getPitch() }, dBearing, dPitch, map.getMaxPitch(), map.getMinPitch());
  camera.position = new mapboxgl.MercatorCoordinate(p.x + next.offset[0], p.y - next.offset[1], p.z + next.offset[2]);
  camera.setPitchBearing(next.pitch, next.bearing);
  // Directo en la transformación: `map.setFreeCameraOptions` avisaría de `moveend` en cada paso (y el
  // diseñador carga la zona con cada uno). Los avisos van como en los gestos de Mapbox: `movestart` al
  // empezar, `move` (y `zoom`, `rotate`, `pitch`) en cada paso y `moveend` al soltar
  const before = [map.getZoom(), map.getBearing(), map.getPitch()];
  (map as unknown as { transform: { setFreeCameraOptions(options: ReturnType<mapboxgl.Map["getFreeCameraOptions"]>): void } }).transform.setFreeCameraOptions(camera);
  map.fire("move");
  if (map.getZoom() !== before[0]) map.fire("zoom");
  if (map.getBearing() !== before[1]) map.fire("rotate");
  if (map.getPitch() !== before[2]) map.fire("pitch");
}

/** Un aro que marca el punto alrededor del que se orbita. */
function ring(map: mapboxgl.Map, at: { x: number; y: number }): HTMLElement {
  const el = document.createElement("div");
  el.className = "orbit-pivot";
  el.style.left = `${at.x}px`;
  el.style.top = `${at.y}px`;
  map.getContainer().appendChild(el);
  return el;
}

export function installPivotOrbit(map: mapboxgl.Map): () => void {
  // Los giros de serie (alrededor del centro), fuera; el pellizco de Mapbox no se usa con dos dedos
  map.dragRotate.disable();
  map.touchPitch.disable();
  const container = map.getContainer();
  const local = (e: { clientX: number; clientY: number }) => {
    const r = map.getCanvasContainer().getBoundingClientRect();
    return { x: e.clientX - r.left, y: e.clientY - r.top };
  };

  // --- Un movimiento: de `movestart` a `moveend` ---------------------------
  let moving = false;
  let snapping = 0;
  const startMove = () => {
    cancelAnimationFrame(snapping);
    snapping = 0;
    map.stop();
    if (!moving) {
      moving = true;
      map.fire("movestart");
    }
  };
  const finishMove = () => {
    snapping = 0;
    if (!moving) return;
    moving = false;
    map.fire("moveend");
  };
  /** Al soltar cerca del norte (a menos de 7°), al norte, como los giros de Mapbox (`bearingSnap`),
   *  girando alrededor del mismo punto. */
  const endMove = (pivot: Pivot) => {
    const from = map.getBearing();
    if (from === 0 || Math.abs(from) >= 7) return finishMove();
    const t0 = performance.now();
    let done = 0;
    const step = () => {
      const k = Math.min(1, (performance.now() - t0) / 250);
      const target = -from * (1 - (1 - k) ** 3);
      turn(map, pivot, target - done, 0);
      done = target;
      if (k < 1) snapping = requestAnimationFrame(step);
      else finishMove();
    };
    snapping = requestAnimationFrame(step);
  };

  // --- Ratón ---------------------------------------------------------------
  let mouse: { pivot: Pivot; last: { x: number; y: number }; ring: HTMLElement } | null = null;
  let swallowClick = false;

  const onMouseMove = (e: MouseEvent) => {
    if (!mouse) return;
    const at = local(e);
    const dx = at.x - mouse.last.x, dy = at.y - mouse.last.y;
    mouse.last = at;
    turn(map, mouse.pivot, dx * BEARING_PER_PX, -dy * PITCH_PER_PX);
    e.preventDefault();
  };
  const onMouseUp = () => {
    if (!mouse) return;
    mouse.ring.remove();
    endMove(mouse.pivot);
    mouse = null;
    window.removeEventListener("mousemove", onMouseMove, true);
    window.removeEventListener("mouseup", onMouseUp, true);
    // El clic que llega al soltar no es un clic (en el diseñador no añade un punto)
    setTimeout(() => (swallowClick = false), 0);
  };
  const onMouseDown = (e: MouseEvent) => {
    const wants = (e.button === 0 && e.ctrlKey) || e.button === 2;
    if (!wants || mouse || (e.target as Element | null)?.closest?.(".mapboxgl-ctrl")) return;
    // Mapbox no mueve el mapa con Ctrl ni con el botón derecho (su giro está apagado), así que el
    // evento sigue su camino: el mapa avisa de `mousedown` (el Globo deja de girar solo)
    e.preventDefault();
    startMove();
    const pivot = pivotAt(map, local(e));
    mouse = { pivot, last: local(e), ring: ring(map, pivot.point) };
    swallowClick = true;
    window.addEventListener("mousemove", onMouseMove, true);
    window.addEventListener("mouseup", onMouseUp, true);
  };
  const onClick = (e: MouseEvent) => {
    if (!swallowClick) return;
    e.stopPropagation();
    e.preventDefault();
  };
  // Ctrl + clic en Mac y el botón derecho abren el menú contextual
  const onContextMenu = (e: MouseEvent) => e.preventDefault();

  // --- Dos dedos -----------------------------------------------------------
  let touch: { pivot: Pivot; angle: number; dist: number; y: [number, number]; ring: HTMLElement } | null = null;
  const pair = (e: TouchEvent) => {
    const a = local(e.touches[0]!), b = local(e.touches[1]!);
    return { a, b, mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }, angle: Math.atan2(b.y - a.y, b.x - a.x), dist: Math.hypot(b.x - a.x, b.y - a.y) };
  };
  let panWasOn = false;
  const onTouchStart = (e: TouchEvent) => {
    if (e.touches.length !== 2) {
      if (touch) {
        e.stopPropagation();
        endTouch();
      }
      return;
    }
    // Los dos dedos son nuestros: Mapbox no los ve. Su arrastre se apaga mientras (y así olvida el
    // primer dedo: al levantar uno, el mapa no da un salto)
    e.preventDefault();
    e.stopPropagation();
    startMove();
    panWasOn = map.dragPan.isEnabled();
    map.dragPan.disable();
    const p = pair(e);
    const pivot = pivotAt(map, p.mid);
    touch = { pivot, angle: p.angle, dist: p.dist, y: [p.a.y, p.b.y], ring: ring(map, pivot.point) };
  };
  const onTouchMove = (e: TouchEvent) => {
    if (!touch || e.touches.length !== 2) return;
    e.preventDefault();
    e.stopPropagation();
    const p = pair(e);
    // Girar los dedos: el mapa los sigue
    let dAngle = p.angle - touch.angle;
    if (dAngle > Math.PI) dAngle -= 2 * Math.PI;
    if (dAngle < -Math.PI) dAngle += 2 * Math.PI;
    // Moverlos juntos arriba o abajo: inclinar (solo si van los dos en el mismo sentido)
    const dyA = p.a.y - touch.y[0], dyB = p.b.y - touch.y[1];
    const dPitch = dyA * dyB > 0 ? (-(dyA + dyB) / 2) * PITCH_PER_PX : 0;
    // El pellizco: acercar o alejar hacia el punto
    const dolly = p.dist > 0 && touch.dist > 0 ? touch.dist / p.dist : 1;
    turn(map, touch.pivot, (-dAngle * 180) / Math.PI, dPitch, dolly);
    touch.angle = p.angle;
    touch.dist = p.dist;
    touch.y = [p.a.y, p.b.y];
  };
  const endTouch = () => {
    if (!touch) return;
    touch.ring.remove();
    endMove(touch.pivot);
    touch = null;
    if (panWasOn) map.dragPan.enable();
  };
  const onTouchEnd = (e: TouchEvent) => {
    if (touch && e.touches.length < 2) {
      e.stopPropagation();
      endTouch();
    }
  };

  container.addEventListener("mousedown", onMouseDown, true);
  container.addEventListener("click", onClick, true);
  container.addEventListener("contextmenu", onContextMenu);
  container.addEventListener("touchstart", onTouchStart, { capture: true, passive: false });
  container.addEventListener("touchmove", onTouchMove, { capture: true, passive: false });
  container.addEventListener("touchend", onTouchEnd, true);
  container.addEventListener("touchcancel", onTouchEnd, true);
  return () => {
    onMouseUp();
    endTouch();
    cancelAnimationFrame(snapping);
    container.removeEventListener("mousedown", onMouseDown, true);
    container.removeEventListener("click", onClick, true);
    container.removeEventListener("contextmenu", onContextMenu);
    container.removeEventListener("touchstart", onTouchStart, true);
    container.removeEventListener("touchmove", onTouchMove, true);
    container.removeEventListener("touchend", onTouchEnd, true);
    container.removeEventListener("touchcancel", onTouchEnd, true);
  };
}
