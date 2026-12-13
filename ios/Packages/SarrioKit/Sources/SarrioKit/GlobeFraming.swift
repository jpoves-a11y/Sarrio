import Foundation

/// Cómo se encuadra y gira el globo de cumbres.
///
/// - Cumbres en una sola zona (a menos de `singleZoneRadius` de su centro): la cámara se inclina
///   sobre ellas y orbita despacio sobre el relieve.
/// - Repartidas (varias zonas o países): la Tierra entera, con el norte arriba, girando sin parar
///   sobre su eje de polo a polo, como se ve desde el espacio.
public enum GlobeFraming {
    /// Grados por segundo del giro de la Tierra: una vuelta cada 2 minutos.
    public static let globeRate = 3.0
    /// Radio de «una misma zona» (un macizo, una sierra).
    public static let singleZoneRadius = 150_000.0

    /// El centro de unos puntos sobre la esfera (media de sus vectores 3D): vale también para puntos a
    /// ambos lados del antimeridiano. nil si no hay puntos o se anulan entre sí (antípodas).
    public static func centroid(_ points: [GeoPoint]) -> GeoPoint? {
        guard !points.isEmpty else { return nil }
        let r = Double.pi / 180
        var x = 0.0, y = 0.0, z = 0.0
        for p in points {
            let lat = p.lat * r, lon = p.lon * r
            x += cos(lat) * cos(lon)
            y += cos(lat) * sin(lon)
            z += sin(lat)
        }
        let n = Double(points.count)
        x /= n; y /= n; z /= n
        let horizontal = (x * x + y * y).squareRoot()
        guard horizontal > 1e-9 || abs(z) > 1e-9 else { return nil }
        return GeoPoint(lat: atan2(z, horizontal) / r, lon: horizontal > 1e-9 ? atan2(y, x) / r : 0)
    }

    /// Todas las cumbres caben en una misma zona (o solo hay una).
    public static func isSingleZone(_ points: [GeoPoint], radius: Double = singleZoneRadius) -> Bool {
        guard points.count > 1 else { return true }
        guard let center = centroid(points) else { return false }
        return points.allSatisfy { Geo.distance(center.lat, center.lon, $0.lat, $0.lon) <= radius }
    }

    /// Grados girados tras `elapsed` segundos con el giro lento de KM2: arranca desde parado y
    /// llega a `rate` °/s en 3 s, sin tirón.
    public static func turned(elapsed t: Double, rate: Double = globeRate) -> Double {
        guard t > 0 else { return 0 }
        return t < 3 ? rate * t * t / 6 : rate * (t - 1.5)
    }

    /// La longitud del centro de la cámara tras `elapsed` segundos de giro desde `start`. Baja con el
    /// tiempo: la Tierra gira hacia el este, así que bajo una cámara quieta pasan longitudes cada vez
    /// más al oeste. Entre -180 y 180.
    public static func spinLongitude(start: Double, elapsed: Double, rate: Double = globeRate) -> Double {
        normalized(start - turned(elapsed: elapsed, rate: rate))
    }

    /// Longitud entre -180 (incluido) y 180 (excluido).
    public static func normalized(_ lon: Double) -> Double {
        let wrapped = (lon + 180).truncatingRemainder(dividingBy: 360)
        return (wrapped < 0 ? wrapped + 360 : wrapped) - 180
    }
}
