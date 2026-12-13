import Foundation

/// Clases de pendiente (en %, en valor absoluto): las del perfil coloreado de la ficha y las de la
/// ruta en el mapa 3D, que comparten colores.
public enum SlopeClass: Int, Sendable, CaseIterable, Comparable {
    /// Menos del 5 %
    case flat
    /// 5-10 %
    case easy
    /// 10-20 %
    case moderate
    /// 20-30 %
    case hard
    /// 30 % o más
    case veryHard

    public init(grade: Double) {
        switch abs(grade) {
        case ..<5: self = .flat
        case ..<10: self = .easy
        case ..<20: self = .moderate
        case ..<30: self = .hard
        default: self = .veryHard
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Un punto del degradado de la ruta: dónde está (0…1 de su longitud) y la pendiente que hay ahí.
public struct SlopeStop: Sendable, Hashable {
    public var progress: Double
    /// Pendiente en %, positiva al subir.
    public var grade: Double

    public init(progress: Double, grade: Double) {
        self.progress = progress
        self.grade = grade
    }

    public var slopeClass: SlopeClass { SlopeClass(grade: grade) }
}

/// La pendiente a lo largo de una ruta, para colorear su línea en el mapa (un degradado sobre el
/// avance de la línea, `line-progress` en Mapbox).
public enum SlopeGradient {
    /// `samples + 1` paradas a intervalos iguales de distancia. La pendiente de cada una es la media
    /// de una ventana centrada de `window` metros (al menos el intervalo entre paradas), así el ruido
    /// de la altitud no la hace saltar. Vacío si la ruta no trae al menos dos altitudes.
    public static func stops(distances: [Double], elevations: [Double?], samples: Int = 120, window: Double = 50) -> [SlopeStop] {
        let known = zip(distances, elevations).compactMap { d, e in e.map { (d: d, e: $0) } }
        guard samples > 0, known.count >= 2, let total = distances.last, total > 1 else { return [] }
        let half = max(window, total / Double(samples)) / 2

        // Altitud tras `d` metros, interpolando entre los puntos que la tienen (búsqueda binaria)
        func elevation(at d: Double) -> Double {
            if d <= known[0].d { return known[0].e }
            if d >= known[known.count - 1].d { return known[known.count - 1].e }
            var low = 0, high = known.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if known[mid].d <= d { low = mid } else { high = mid }
            }
            let a = known[low], b = known[high]
            let span = b.d - a.d
            return span > 0 ? a.e + (b.e - a.e) * (d - a.d) / span : a.e
        }

        return (0...samples).map { i in
            let progress = Double(i) / Double(samples)
            let d = total * progress
            let from = max(0, d - half), to = min(total, d + half)
            let grade = to - from >= 1 ? (elevation(at: to) - elevation(at: from)) / (to - from) * 100 : 0
            return SlopeStop(progress: progress, grade: grade)
        }
    }

    /// Para un tramo de GPS tal cual (la ruta de un mapa de cumbre).
    public static func stops(track: [TrackPoint], samples: Int = 120, window: Double = 50) -> [SlopeStop] {
        guard track.count >= 2 else { return [] }
        var distances: [Double] = [0]
        distances.reserveCapacity(track.count)
        for i in 1..<track.count { distances.append(distances[i - 1] + Geo.distance(track[i - 1], track[i])) }
        return stops(distances: distances, elevations: track.map(\.elevation), samples: samples, window: window)
    }
}

extension ReplayPlan {
    /// La pendiente a lo largo de la ruta del replay (la línea que se dibuja es `points`).
    public func slopeStops(samples: Int = 120) -> [SlopeStop] {
        SlopeGradient.stops(distances: cumulative, elevations: elevations, samples: samples)
    }
}
