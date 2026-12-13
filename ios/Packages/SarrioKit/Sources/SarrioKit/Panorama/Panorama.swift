import Foundation

/// Ángulos de lo que se ve a lo lejos, con la curvatura de la Tierra y la refracción del aire.
public enum Sight {
    /// Coeficiente de refracción estándar: la luz se curva y deja ver algo más allá del horizonte geométrico.
    public static let refraction = 0.13

    /// Elevación (grados sobre la horizontal) de un punto de `height` metros a `distance` metros, visto
    /// con los ojos a `eye` metros.
    public static func elevationAngle(height: Double, distance: Double, eye: Double) -> Double {
        guard distance > 0 else { return height >= eye ? 90 : -90 }
        let drop = distance * distance / (2 * Geo.earthRadius) * (1 - refraction)
        return atan2(height - eye - drop, distance) * 180 / .pi
    }

    /// Rumbo inicial de A a B: grados desde el norte, en sentido horario (0..<360).
    public static func bearing(fromLat aLat: Double, fromLon aLon: Double, toLat bLat: Double, toLon bLon: Double) -> Double {
        let r = Double.pi / 180
        let y = sin((bLon - aLon) * r) * cos(bLat * r)
        let x = cos(aLat * r) * sin(bLat * r) - sin(aLat * r) * cos(bLat * r) * cos((bLon - aLon) * r)
        return normalizedAzimuth(atan2(y, x) / r)
    }

    /// Un acimut entre 0 (incluido) y 360.
    public static func normalizedAzimuth(_ azimuth: Double) -> Double {
        var a = azimuth.truncatingRemainder(dividingBy: 360)
        if a < 0 { a += 360 }
        return a >= 360 ? 0 : a
    }

    /// Diferencia de acimut más corta de `a` a `b` (−180…180).
    public static func azimuthDifference(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return d
    }

    /// «N», «NE», «E»… (ocho rumbos).
    public static func cardinal(_ azimuth: Double) -> String {
        ["N", "NE", "E", "SE", "S", "SO", "O", "NO"][Int((normalizedAzimuth(azimuth) + 22.5) / 45) % 8]
    }
}

/// Lo que se ve desde un punto: el horizonte en 360°, las crestas (las siluetas de las montañas, de
/// cerca a lejos) y los picos que se ven de verdad: los que tapa una montaña delante no cuentan.
/// Acimut en grados desde el norte en sentido horario; elevación en grados sobre la horizontal.
public struct Panorama: Sendable {
    public struct Observer: Sendable, Equatable {
        public var lat: Double
        public var lon: Double
        /// Altitud de los ojos, en metros.
        public var elevation: Double

        public init(lat: Double, lon: Double, elevation: Double) {
            self.lat = lat
            self.lon = lon
            self.elevation = elevation
        }
    }

    /// Un pico a la vista.
    public struct SightedPeak: Sendable, Identifiable {
        public var peak: Peak
        public var azimuth: Double
        public var elevation: Double
        /// Metros desde el observador.
        public var distance: Double
        /// Forma parte del horizonte (recortado contra el cielo).
        public var onSkyline: Bool
        public var id: Int64 { peak.id }
    }

    /// Un punto de una cresta.
    public struct RidgePoint: Sendable {
        public var azimuth: Double
        public var elevation: Double
        public var distance: Double
    }

    public let observer: Observer
    /// Ángulo del horizonte en cada acimut, de 0 a 360 en pasos iguales.
    public let skyline: [Double]
    /// A qué distancia está el horizonte en cada uno de esos acimuts.
    public let skylineDistance: [Double]
    /// Las crestas, cada una una línea de puntos de izquierda a derecha.
    public let ridges: [[RidgePoint]]
    /// Picos a la vista, de más a menos destacados.
    public let peaks: [SightedPeak]
    /// false sin relieve (no descargado): los picos se calculan sin saber qué los tapa.
    public let hasTerrain: Bool

    public init(observer: Observer, skyline: [Double], skylineDistance: [Double], ridges: [[RidgePoint]],
                peaks: [SightedPeak], hasTerrain: Bool) {
        self.observer = observer
        self.skyline = skyline
        self.skylineDistance = skylineDistance
        self.ridges = ridges
        self.peaks = peaks
        self.hasTerrain = hasTerrain
    }

    /// El horizonte en un acimut cualquiera (interpolado).
    public func skylineAngle(at azimuth: Double) -> Double {
        guard !skyline.isEmpty else { return 0 }
        let n = skyline.count
        let x = Sight.normalizedAzimuth(azimuth) / 360 * Double(n)
        let i = Int(x) % n, j = (i + 1) % n
        let f = x - Double(Int(x))
        return skyline[i] * (1 - f) + skyline[j] * f
    }
}

/// Calcula el `Panorama` desde un punto con el relieve y los picos de la zona.
public enum PanoramaBuilder {
    public struct Options: Sendable {
        /// Hasta dónde se mira, en metros.
        public var radius: Double = 80_000
        /// Rayos alrededor (1440: uno cada cuarto de grado).
        public var azimuthSteps: Int = 1440
        /// Primer paso a lo largo de cada rayo; luego crece con la distancia (`stepGrowth` de ella).
        public var firstStep: Double = 20
        public var stepGrowth: Double = 0.004
        /// Como mucho tantos picos a la vista.
        public var maxPeaks: Int = 400

        public init() {}
    }

    public static func build(observer: Panorama.Observer, model: ElevationModel, peaks: [Peak], options: Options = Options()) -> Panorama {
        // Distancias de cada muestra de los rayos (más juntas cerca)
        var distances: [Double] = []
        var d = options.firstStep
        while d <= options.radius {
            distances.append(d)
            d += max(options.firstStep, d * options.stepGrowth)
        }
        let samples = distances.count
        let n = max(1, options.azimuthSteps)
        let hasTerrain = !model.isEmpty

        var skyline = [Double](repeating: 0, count: n)
        var skylineDistance = [Double](repeating: options.radius, count: n)
        // El máximo ángulo visto hasta cada muestra de cada rayo (para saber qué tapa a cada pico)
        var profile = [Float](repeating: -90, count: hasTerrain ? n * samples : 0)
        // Siluetas de cada rayo: donde lo visible pasa a quedar tapado (el filo de una cresta)
        var silhouettes = [[(elevation: Double, distance: Double)]](repeating: [], count: n)

        if hasTerrain {
            let r = Double.pi / 180
            let lat1 = observer.lat * r, lon1 = observer.lon * r
            let sinLat1 = sin(lat1), cosLat1 = cos(lat1)
            let sinDelta = distances.map { sin($0 / Geo.earthRadius) }
            let cosDelta = distances.map { cos($0 / Geo.earthRadius) }
            let eye = observer.elevation

            for j in 0..<n {
                let azimuth = Double(j) * 360 / Double(n) * r
                let sinA = sin(azimuth), cosA = cos(azimuth)
                var best = -90.0, bestDistance = options.radius
                var visibleRun = false
                var hiddenSince: Double?
                var lastVisible: (elevation: Double, distance: Double)?
                var events: [(elevation: Double, distance: Double)] = []
                for i in 0..<samples {
                    let sinLat2 = sinLat1 * cosDelta[i] + cosLat1 * sinDelta[i] * cosA
                    let lat2 = asin(sinLat2)
                    let lon2 = lon1 + atan2(sinA * sinDelta[i] * cosLat1, cosDelta[i] - sinLat1 * sinLat2)
                    if let h = model.elevation(lat: lat2 / r, lon: lon2 / r) {
                        let angle = Sight.elevationAngle(height: h, distance: distances[i], eye: eye)
                        if angle > best {
                            // Visible. Si veníamos de un tramo tapado lo bastante largo, la silueta de
                            // antes era el filo de una cresta con un valle detrás
                            if let since = hiddenSince, let edge = lastVisible, distances[i] - since >= max(250, edge.distance * 0.04) {
                                events.append(edge)
                            }
                            hiddenSince = nil
                            best = angle
                            bestDistance = distances[i]
                            visibleRun = true
                            lastVisible = (angle, distances[i])
                        } else if visibleRun {
                            visibleRun = false
                            hiddenSince = distances[i]
                        }
                    }
                    profile[j * samples + i] = Float(best)
                }
                // El horizonte siempre es una silueta
                if best > -90 {
                    events.append((best, bestDistance))
                    skyline[j] = best
                    skylineDistance[j] = bestDistance
                }
                silhouettes[j] = events
            }
        }

        let ridges = hasTerrain ? link(silhouettes, steps: n) : []

        // Picos a la vista
        var sighted: [Panorama.SightedPeak] = []
        for peak in peaks {
            guard !peak.displayName.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let distance = Geo.distance(observer.lat, observer.lon, peak.lat, peak.lon)
            guard distance >= 150, distance <= options.radius else { continue }
            guard let height = peak.ele ?? model.elevation(lat: peak.lat, lon: peak.lon) else { continue }
            let azimuth = Sight.bearing(fromLat: observer.lat, fromLon: observer.lon, toLat: peak.lat, toLon: peak.lon)
            let angle = Sight.elevationAngle(height: height, distance: distance, eye: observer.elevation)
            var onSkyline = false
            if hasTerrain {
                // Lo más alto que se ve en su dirección antes de llegar a él (con un margen: el relieve
                // suaviza la cima y no debe taparla)
                let j = Int((azimuth / 360 * Double(n)).rounded()) % n
                let reach = distance - max(120, distance * 0.015)
                var k = -1
                var low = 0, high = samples - 1
                while low <= high {
                    let mid = (low + high) / 2
                    if distances[mid] <= reach { k = mid; low = mid + 1 } else { high = mid - 1 }
                }
                if k >= 0, Double(profile[j * samples + k]) > angle + 0.05 { continue }
                onSkyline = abs(angle - skyline[j]) < 0.25
            } else if distance > 40_000 {
                // Sin relieve no se sabe qué tapa: solo los cercanos
                continue
            }
            sighted.append(Panorama.SightedPeak(peak: peak, azimuth: azimuth, elevation: angle, distance: distance, onSkyline: onSkyline))
        }
        // Primero los recortados contra el cielo; luego los más altos y cercanos
        sighted.sort { score($0) > score($1) }
        if sighted.count > options.maxPeaks { sighted.removeLast(sighted.count - options.maxPeaks) }

        return Panorama(observer: observer, skyline: skyline, skylineDistance: skylineDistance, ridges: ridges,
                        peaks: sighted, hasTerrain: hasTerrain)
    }

    /// Lo destacado que es un pico a la vista (para elegir qué nombres caben).
    public static func score(_ p: Panorama.SightedPeak) -> Double {
        (p.onSkyline ? 1_000 : 0) + (p.peak.ele ?? 0) / 4 + p.elevation * 40 - p.distance / 200
    }

    /// Une las siluetas de rayos vecinos en crestas: el mismo filo aparece en el rayo de al lado a una
    /// distancia y un ángulo parecidos. Las crestas muy cortas (ruido) se descartan.
    static func link(_ silhouettes: [[(elevation: Double, distance: Double)]], steps n: Int) -> [[Panorama.RidgePoint]] {
        struct Chain { var points: [Panorama.RidgePoint]; var open = true }
        var chains: [Chain] = []
        var openIndices: [Int] = []
        for j in 0..<n {
            let azimuth = Double(j) * 360 / Double(n)
            var used = Set<Int>()
            var nextOpen: [Int] = []
            for event in silhouettes[j].sorted(by: { $0.distance < $1.distance }) {
                var best: (index: Int, cost: Double)?
                for c in openIndices where !used.contains(c) {
                    guard let last = chains[c].points.last else { continue }
                    let dd = abs(last.distance - event.distance)
                    let de = abs(last.elevation - event.elevation)
                    guard dd <= last.distance * 0.12 + 150, de <= 0.8 else { continue }
                    let cost = dd / (last.distance + 1) + de / 0.8
                    if best == nil || cost < best!.cost { best = (c, cost) }
                }
                let point = Panorama.RidgePoint(azimuth: azimuth, elevation: event.elevation, distance: event.distance)
                if let best {
                    chains[best.index].points.append(point)
                    used.insert(best.index)
                    nextOpen.append(best.index)
                } else {
                    chains.append(Chain(points: [point]))
                    nextOpen.append(chains.count - 1)
                }
            }
            openIndices = nextOpen
        }
        let minPoints = max(4, n / 240)
        return chains.map(\.points).filter { $0.count >= minPoints }
    }
}
