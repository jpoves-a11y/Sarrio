import Foundation

/// Orbitar alrededor de un punto: la cámara gira entera alrededor del pivote —su posición y su
/// orientación con el mismo giro—, así que el pivote se ve siempre en el mismo punto de la pantalla,
/// como en Google Earth. Lo usan los gestos de dos dedos de los mapas 3D (y su port en la web,
/// `web/src/kit/orbit.ts`, con Ctrl + arrastrar).
///
/// - `offset`: la cámara respecto al pivote, en metros (este, norte, arriba).
/// - `bearing`: rumbo en grados (0 = norte, en el sentido de las agujas del reloj).
/// - `pitch`: inclinación en grados (0 = mirando abajo, 90 = al horizonte).
/// - El rumbo gira alrededor del eje vertical que pasa por el pivote; la inclinación, alrededor del eje
///   horizontal de la cámara (su derecha) que pasa por el pivote.
public enum PivotOrbit {
    public struct Camera: Sendable, Equatable {
        /// Este, norte, arriba (m).
        public var offset: SIMD3<Double>
        public var bearing: Double
        public var pitch: Double

        public init(offset: SIMD3<Double>, bearing: Double, pitch: Double) {
            self.offset = offset
            self.bearing = bearing
            self.pitch = pitch
        }
    }

    private static let rad = Double.pi / 180

    /// La cámara tras girar `deltaBearing` de rumbo y `deltaPitch` de inclinación alrededor del pivote. La
    /// inclinación se queda entre `minPitch` y `maxPitch` (el giro se recorta si hace falta).
    public static func orbit(_ camera: Camera, deltaBearing: Double, deltaPitch: Double,
                             maxPitch: Double = 85, minPitch: Double = 0) -> Camera {
        let pitch = min(maxPitch, max(minPitch, camera.pitch + deltaPitch))
        let dPitch = pitch - camera.pitch
        var e = camera.offset.x, n = camera.offset.y
        let u = camera.offset.z

        // 1. Rumbo: en el sentido de las agujas del reloj, visto desde arriba
        let t = deltaBearing * rad
        (e, n) = (e * cos(t) + n * sin(t), -e * sin(t) + n * cos(t))

        // 2. Inclinación: en el plano vertical de la mirada, alrededor de la derecha de la cámara
        let b = (camera.bearing + deltaBearing) * rad
        let hx = sin(b), hy = cos(b) // al frente, en horizontal
        let rx = cos(b), ry = -sin(b) // a la derecha
        let along = e * hx + n * hy
        let right = e * rx + n * ry
        let p = dPitch * rad
        let along2 = along * cos(p) - u * sin(p)
        let up2 = along * sin(p) + u * cos(p)
        let bearing = (camera.bearing + deltaBearing).truncatingRemainder(dividingBy: 360)
        return Camera(
            offset: SIMD3(along2 * hx + right * rx, along2 * hy + right * ry, up2),
            bearing: bearing < 0 ? bearing + 360 : bearing,
            pitch: pitch
        )
    }

    /// Dónde ve la cámara el pivote, en sus propios ejes (derecha, arriba, al frente): si no cambia al
    /// orbitar, el pivote no se mueve en la pantalla.
    public static func pivotInView(_ camera: Camera) -> SIMD3<Double> {
        let b = camera.bearing * rad, p = camera.pitch * rad
        let h = SIMD3(sin(b), cos(b), 0)
        let forward = SIMD3(h.x * sin(p), h.y * sin(p), -cos(p))
        let right = SIMD3(cos(b), -sin(b), 0)
        let up = SIMD3(h.x * cos(p), h.y * cos(p), sin(p))
        let d = -camera.offset
        return SIMD3((d * right).sum(), (d * up).sum(), (d * forward).sum())
    }

    /// La cámara respecto al pivote en metros (este, norte, arriba), desde sus coordenadas. A la escala
    /// de un mapa (unos km) sobra con un plano local.
    public static func offset(camera: GeoPoint, cameraAltitude: Double, pivot: GeoPoint, pivotAltitude: Double) -> SIMD3<Double> {
        let k = 111_195.0
        return SIMD3((camera.lon - pivot.lon) * k * cos(pivot.lat * rad), (camera.lat - pivot.lat) * k, cameraAltitude - pivotAltitude)
    }

    /// Lo contrario: las coordenadas y la altitud de la cámara a `offset` del pivote.
    public static func location(offset: SIMD3<Double>, pivot: GeoPoint, pivotAltitude: Double) -> (point: GeoPoint, altitude: Double) {
        let k = 111_195.0
        let point = GeoPoint(lat: pivot.lat + offset.y / k, lon: pivot.lon + offset.x / (k * cos(pivot.lat * rad)))
        return (point, pivotAltitude + offset.z)
    }
}
