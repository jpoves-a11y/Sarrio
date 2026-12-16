import Foundation

/// Dónde vas sobre una ruta por hacer y cuánto te queda.
public struct NavigationState: Sendable, Equatable {
    /// Metros recorridos a lo largo de la ruta (tu posición proyectada sobre ella).
    public var distanceDone: Double = 0
    public var distanceRemaining: Double = 0
    public var gainRemaining: Double = 0
    public var lossRemaining: Double = 0
    /// Segundos que quedan, según MIDE.
    public var timeRemaining: TimeInterval = 0
    /// 0…1 de la ruta.
    public var fraction: Double = 0
    /// Metros desde tu posición hasta la ruta.
    public var distanceToRoute: Double = 0
    /// Llevas un rato lejos de la ruta (no un salto del GPS).
    public var offRoute = false
    /// Has llegado al final.
    public var arrived = false
    /// Tu posición sobre la ruta.
    public var snapped: GeoPoint?

    public init() {}
}

/// Sigue tu posición sobre una ruta:
///
/// - proyecta cada lectura del GPS sobre el tramo más cercano, buscando cerca de donde ibas para no
///   saltar al otro sentido en las rutas de ida y vuelta (si te has perdido, busca en toda la ruta);
/// - avisa del desvío solo si sigues lejos un rato (`offRouteDistance` durante `offRouteDelay`), y no
///   hace caso de las lecturas poco precisas;
/// - da lo que queda: distancia, desniveles y tiempo MIDE.
public struct RouteNavigator: Sendable {
    public let points: [TrackPoint]
    public var offRouteDistance = 50.0
    public var offRouteDelay: TimeInterval = 25
    /// Lecturas con un error mayor (m) se ignoran.
    public var maxAccuracy = 50.0
    /// Metros alrededor de la última posición en los que se busca primero.
    public var searchBehind = 300.0
    public var searchAhead = 1_500.0
    /// Llegada: a tantos metros del final y con la mayor parte de la ruta hecha.
    public var arrivalRadius = 30.0

    public private(set) var state = NavigationState()

    private let cumulativeDistance: [Double]
    private let cumulativeGain: [Double]
    private let cumulativeLoss: [Double]
    private var offSince: Date?

    public var totalDistance: Double { cumulativeDistance.last ?? 0 }

    public init(points: [TrackPoint]) {
        self.points = points
        let c = RouteEstimate.cumulative(points, threshold: 3)
        cumulativeDistance = c.distance
        cumulativeGain = c.gain
        cumulativeLoss = c.loss
        state = remaining(at: 0)
        state.snapped = points.first.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
    }

    // MARK: - Lecturas

    /// Una lectura del GPS. Devuelve el estado nuevo (o el de antes si la lectura no es fiable).
    @discardableResult
    public mutating func update(latitude: Double, longitude: Double, accuracy: Double, time: Date) -> NavigationState {
        guard points.count >= 2, accuracy >= 0, accuracy <= maxAccuracy else { return state }
        let previous = state.distanceDone

        // Primero cerca de donde ibas; si así quedas lejos, en toda la ruta
        var match = closest(latitude: latitude, longitude: longitude, along: previous, window: (previous - searchBehind)...(previous + searchAhead))
        if match == nil || match!.distance > offRouteDistance {
            if let global = closest(latitude: latitude, longitude: longitude, along: previous, window: nil),
               global.distance < (match?.distance ?? .infinity) - 20 {
                match = global
            }
        }
        guard let match else { return state }

        var next = remaining(at: match.along)
        next.distanceToRoute = match.distance
        next.snapped = match.point

        if match.distance > offRouteDistance {
            offSince = offSince ?? time
            next.offRoute = time.timeIntervalSince(offSince!) >= offRouteDelay
        } else {
            offSince = nil
            next.offRoute = false
        }

        let end = points[points.count - 1]
        let toEnd = Geo.distance(latitude, longitude, end.latitude, end.longitude)
        next.arrived = state.arrived || (toEnd <= arrivalRadius && next.fraction >= 0.8)
        state = next
        return state
    }

    /// La siguiente cosa (una cima, por ejemplo) que te queda por delante en la ruta, y a cuántos metros.
    public func upcoming<Item>(_ items: [Item], location: (Item) -> GeoPoint, tolerance: Double = 30) -> (item: Item, distance: Double)? {
        items
            .compactMap { item -> (Item, Double)? in
                let p = location(item)
                guard let match = closest(latitude: p.lat, longitude: p.lon, along: state.distanceDone, window: (state.distanceDone - tolerance)...Double.infinity)
                else { return nil }
                return (item, match.along - state.distanceDone)
            }
            .filter { $0.1 >= -tolerance }
            .min { $0.1 < $1.1 }
            .map { (item: $0.0, distance: max(0, $0.1)) }
    }

    /// Metros desde el inicio de la ruta hasta el punto de ella más cercano a una posición.
    public func distanceAlong(latitude: Double, longitude: Double) -> Double? {
        closest(latitude: latitude, longitude: longitude, along: 0, window: nil)?.along
    }

    // MARK: - Geometría

    private struct Match {
        var along: Double
        var distance: Double
        var point: GeoPoint
    }

    /// El tramo más cercano. Entre los casi igual de cerca (±20 m), el que queda más cerca de `along`,
    /// prefiriendo seguir hacia delante: así, en una ida y vuelta, sigues en el sentido en que ibas.
    private func closest(latitude: Double, longitude: Double, along: Double, window: ClosedRange<Double>?) -> Match? {
        guard points.count >= 2 else { return nil }
        var candidates: [Match] = []
        let cosLat = cos(latitude * .pi / 180)
        let meters = 111_195.0
        for i in 0 ..< points.count - 1 {
            let start = cumulativeDistance[i], end = cumulativeDistance[i + 1]
            if let window, end < window.lowerBound || start > window.upperBound { continue }
            let a = points[i], b = points[i + 1]
            // Plano local en metros alrededor de la posición
            let ax = (a.longitude - longitude) * cosLat * meters, ay = (a.latitude - latitude) * meters
            let bx = (b.longitude - longitude) * cosLat * meters, by = (b.latitude - latitude) * meters
            let dx = bx - ax, dy = by - ay
            let length2 = dx * dx + dy * dy
            let t = length2 > 0 ? min(1, max(0, -(ax * dx + ay * dy) / length2)) : 0
            let px = ax + t * dx, py = ay + t * dy
            let distance = (px * px + py * py).squareRoot()
            let lat = a.latitude + (b.latitude - a.latitude) * t
            let lon = a.longitude + (b.longitude - a.longitude) * t
            candidates.append(Match(along: start + t * (end - start), distance: distance, point: GeoPoint(lat: lat, lon: lon)))
        }
        guard let best = candidates.min(by: { $0.distance < $1.distance }) else { return nil }
        return candidates
            .filter { $0.distance <= best.distance + 20 }
            .min { Self.cost($0.along, from: along) < Self.cost($1.along, from: along) }
    }

    /// Cuánto «cuesta» pasar de `from` a `along`: ir hacia atrás cuenta el triple que avanzar.
    private static func cost(_ along: Double, from: Double) -> Double {
        along >= from ? along - from : (from - along) * 3
    }

    /// Lo que queda desde un punto de la ruta.
    private func remaining(at along: Double) -> NavigationState {
        var s = NavigationState()
        let total = totalDistance
        let clamped = min(max(0, along), total)
        s.distanceDone = clamped
        s.distanceRemaining = total - clamped
        s.fraction = total > 0 ? clamped / total : 0
        let gainDone = interpolate(cumulativeGain, at: clamped)
        let lossDone = interpolate(cumulativeLoss, at: clamped)
        s.gainRemaining = max(0, (cumulativeGain.last ?? 0) - gainDone)
        s.lossRemaining = max(0, (cumulativeLoss.last ?? 0) - lossDone)
        s.timeRemaining = RouteEstimate.mide(distance: s.distanceRemaining, gain: s.gainRemaining, loss: s.lossRemaining)
        return s
    }

    private func interpolate(_ values: [Double], at along: Double) -> Double {
        guard values.count >= 2 else { return values.first ?? 0 }
        var lo = 0, hi = cumulativeDistance.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulativeDistance[mid] <= along { lo = mid } else { hi = mid }
        }
        let span = cumulativeDistance[hi] - cumulativeDistance[lo]
        let t = span > 0 ? (along - cumulativeDistance[lo]) / span : 0
        return values[lo] + (values[hi] - values[lo]) * t
    }
}

extension RouteEstimate {
    /// Los puntos de la ruta con la hora MIDE a la que pasarías por cada uno saliendo a `departure`
    /// (para el vuelo 3D de una ruta por hacer).
    public static func timed(_ points: [TrackPoint], departure: Date, threshold: Double = 3) -> [TrackPoint] {
        let c = cumulative(points, threshold: threshold)
        return points.indices.map { i in
            var p = points[i]
            p.time = departure.addingTimeInterval(mide(distance: c.distance[i], gain: c.gain[i], loss: c.loss[i]))
            return p
        }
    }
}

extension SunPosition {
    /// Altura del centro del sol en la salida y la puesta oficiales (refracción y radio del disco).
    static let horizon = -0.833

    /// La puesta de sol de ese día en ese punto (nil en el sol de medianoche o la noche polar).
    public static func sunset(at point: GeoPoint, on day: Date, timeZone: TimeZone = .current) -> Date? {
        crossing(at: point, on: day, timeZone: timeZone, fromHour: 12, rising: false)
    }

    /// La salida del sol de ese día en ese punto.
    public static func sunrise(at point: GeoPoint, on day: Date, timeZone: TimeZone = .current) -> Date? {
        crossing(at: point, on: day, timeZone: timeZone, fromHour: 0, rising: true)
    }

    /// Busca en pasos de 10 min durante 12 h y afina al minuto.
    private static func crossing(at point: GeoPoint, on day: Date, timeZone: TimeZone, fromHour: Int, rising: Bool) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // La hora solar se desplaza con la longitud: se busca desde la hora local, ajustada al meridiano
        let localStart = calendar.date(bySettingHour: fromHour, minute: 0, second: 0, of: day) ?? day
        let above: (Date) -> Bool = { elevation(at: point, date: $0) > horizon }
        var t = localStart
        let end = localStart.addingTimeInterval(14 * 3_600)
        while t < end {
            let next = t.addingTimeInterval(600)
            if above(t) != above(next), above(next) == rising {
                var fine = t
                while fine < next, above(fine) != rising { fine = fine.addingTimeInterval(60) }
                return fine
            }
            t = next
        }
        return nil
    }
}
