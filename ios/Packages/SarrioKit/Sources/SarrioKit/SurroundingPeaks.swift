import Foundation

/// Los picos que se ven alrededor de una ruta (o de una cima), para nombrarlos en el mapa 3D.
///
/// Se eligen los más altos y cercanos, sin amontonarse y sin repetir las cumbres de la salida, que
/// ya llevan su bandera. Cada 100 m de distancia a la ruta cuentan como 10 m menos de altitud: un
/// pico algo más bajo junto al camino gana a uno algo más alto en el horizonte.
public enum SurroundingPeaks {
    public static func select(
        from candidates: [Peak],
        near route: [GeoPoint],
        excluding summits: [GeoPoint] = [],
        margin: Double = 2_500,
        limit: Int = 12,
        spacing: Double = 600,
        summitClearance: Double = 250
    ) -> [Peak] {
        guard !route.isEmpty, limit > 0 else { return [] }
        // Con unos 200 puntos de la ruta basta para medir distancias de cientos de metros
        let step = max(1, route.count / 200)
        let probe = stride(from: 0, to: route.count, by: step).map { route[$0] } + [route[route.count - 1]]
        guard let box = BoundingBox(points: probe.map { TrackPoint(latitude: $0.lat, longitude: $0.lon) })?.expanded(byMeters: margin) else { return [] }

        var scored: [(peak: Peak, ele: Double, score: Double)] = []
        for peak in candidates {
            guard let ele = peak.ele, !peak.displayName.trimmingCharacters(in: .whitespaces).isEmpty,
                  box.contains(latitude: peak.lat, longitude: peak.lon) else { continue }
            if summits.contains(where: { Geo.distance($0.lat, $0.lon, peak.lat, peak.lon) < summitClearance }) { continue }
            var nearest = Double.infinity
            for p in probe {
                nearest = min(nearest, Geo.distance(p.lat, p.lon, peak.lat, peak.lon))
                if nearest < 50 { break }
            }
            guard nearest <= margin else { continue }
            scored.append((peak, ele, ele - nearest * 0.1))
        }

        // De mejor a peor, cada uno solo si no está pegado a otro ya elegido
        var chosen: [(peak: Peak, ele: Double)] = []
        for candidate in scored.sorted(by: { $0.score != $1.score ? $0.score > $1.score : $0.peak.id < $1.peak.id }) {
            guard chosen.count < limit else { break }
            let crowded = chosen.contains { Geo.distance($0.peak.lat, $0.peak.lon, candidate.peak.lat, candidate.peak.lon) < spacing }
            if !crowded { chosen.append((candidate.peak, candidate.ele)) }
        }
        return chosen.sorted { $0.ele != $1.ele ? $0.ele > $1.ele : $0.peak.id < $1.peak.id }.map(\.peak)
    }
}
