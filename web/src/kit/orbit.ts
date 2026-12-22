/**
 * Orbitar alrededor de un punto (port de `PivotOrbit.swift`): la cámara gira entera alrededor del
 * pivote —su posición y su orientación con el mismo giro—, así que el pivote se ve siempre en el mismo
 * punto de la pantalla, como en Google Earth.
 *
 * - `offset`: la cámara respecto al pivote, en metros este, norte y arriba (o en cualquier unidad igual
 *   en los tres ejes: las coordenadas Mercator de la cámara libre de Mapbox, por ejemplo).
 * - `bearing`: rumbo de la cámara en grados (0 = norte, en el sentido de las agujas del reloj).
 * - `pitch`: inclinación en grados (0 = mirando abajo, 90 = al horizonte).
 * - El rumbo gira alrededor del eje vertical que pasa por el pivote; la inclinación, alrededor del
 *   eje horizontal de la cámara (su derecha) que pasa por el pivote.
 */
export type Vec3 = [number, number, number];

export interface OrbitCamera {
  offset: Vec3;
  bearing: number;
  pitch: number;
}

const RAD = Math.PI / 180;

export function orbit(camera: OrbitCamera, deltaBearing: number, deltaPitch: number, maxPitch = 85, minPitch = 0): OrbitCamera {
  // La inclinación, dentro de sus límites (el giro se recorta si hace falta)
  const pitch = Math.min(maxPitch, Math.max(minPitch, camera.pitch + deltaPitch));
  const dPitch = pitch - camera.pitch;
  let [e, n, u] = camera.offset;

  // 1. Rumbo: en el sentido de las agujas del reloj, visto desde arriba
  const t = deltaBearing * RAD;
  const c = Math.cos(t), s = Math.sin(t);
  [e, n] = [e * c + n * s, -e * s + n * c];

  // 2. Inclinación: en el plano vertical de la mirada, alrededor de la derecha de la cámara
  const b = (camera.bearing + deltaBearing) * RAD;
  const hx = Math.sin(b), hy = Math.cos(b); // al frente, en horizontal
  const rx = Math.cos(b), ry = -Math.sin(b); // a la derecha
  const along = e * hx + n * hy;
  const right = e * rx + n * ry;
  const p = dPitch * RAD;
  const cp = Math.cos(p), sp = Math.sin(p);
  const along2 = along * cp - u * sp;
  const up2 = along * sp + u * cp;
  return {
    offset: [along2 * hx + right * rx, along2 * hy + right * ry, up2],
    bearing: (((camera.bearing + deltaBearing) % 360) + 360) % 360,
    pitch,
  };
}

/**
 * Dónde ve la cámara el pivote, en sus propios ejes (derecha, arriba, al frente): si no cambia al
 * orbitar, el pivote no se mueve en la pantalla.
 */
export function pivotInView(camera: OrbitCamera): Vec3 {
  const b = camera.bearing * RAD, p = camera.pitch * RAD;
  const h: Vec3 = [Math.sin(b), Math.cos(b), 0];
  const forward: Vec3 = [h[0] * Math.sin(p), h[1] * Math.sin(p), -Math.cos(p)];
  const right: Vec3 = [Math.cos(b), -Math.sin(b), 0];
  const up: Vec3 = [h[0] * Math.cos(p), h[1] * Math.cos(p), Math.sin(p)];
  const d: Vec3 = [-camera.offset[0], -camera.offset[1], -camera.offset[2]];
  const dot = (a: Vec3, v: Vec3) => a[0] * v[0] + a[1] * v[1] + a[2] * v[2];
  return [dot(d, right), dot(d, up), dot(d, forward)];
}
