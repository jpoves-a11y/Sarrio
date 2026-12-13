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

/// Lo que se ve desde un punto: el horizonte en 360° (una línea continua), las crestas que se
/// recortan por delante de él (las siluetas de las montañas de delante, largas y bien separadas) y
/// los picos que se ven de verdad: los que tapa una montaña delante no cuentan.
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
    /// Las crestas por delante del horizonte (sin él), de más a menos importantes: cada una, una línea
    /// de puntos de izquierda a derecha, ya suavizada.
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

    /// El horizonte como una sola línea continua de 360°: un punto por rayo, suavizado unos
    /// `smoothing` grados a cada lado (sin los escalones del relieve). Vacío sin relieve.
    public func skylineContour(smoothing: Double = 0.5) -> [RidgePoint] {
        guard hasTerrain, !skyline.isEmpty, skylineDistance.count == skyline.count else { return [] }
        let n = skyline.count, step = 360 / Double(n)
        let radius = min(n / 4, max(0, Int((smoothing / step).rounded())))
        let elevations = PanoramaBuilder.smooth(skyline, radius: radius, circular: true)
        return (0..<n).map { RidgePoint(azimuth: Double($0) * step, elevation: elevations[$0], distance: skylineDistance[$0]) }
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
        // Siluetas de cada rayo por delante del horizonte: donde lo visible pasa a quedar tapado (el
        // filo de una cresta con un valle detrás). El horizonte va aparte, como una línea continua
        var silhouettes = [[Silhouette]](repeating: [], count: n)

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
                var events: [Silhouette] = []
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
                                events.append(Silhouette(elevation: edge.elevation, distance: edge.distance,
                                                         depth: distances[i] - edge.distance))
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
                if best > -90 {
                    skyline[j] = best
                    skylineDistance[j] = bestDistance
                }
                silhouettes[j] = events
            }
        }

        let ridges = hasTerrain ? organize(link(silhouettes, steps: n), skyline: skyline, steps: n) : []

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

    /// Un filo visto en un rayo, y cuánto valle esconde detrás (metros tapados hasta que vuelve a
    /// verse terreno): cuanto más hondo, más se nota en la imagen.
    struct Silhouette: Sendable {
        var elevation: Double
        var distance: Double
        var depth: Double
    }

    /// Una cresta mientras se une: sus siluetas y el rayo de cada una. Los rayos se cuentan seguidos
    /// pasado el norte (…, n − 1, n, n + 1…): una cresta que lo cruza no se parte.
    struct Chain: Sendable {
        var bins: [Int] = []
        var points: [Silhouette] = []
    }

    /// Une las siluetas de rayos vecinos en crestas: el mismo filo aparece en el rayo de al lado a una
    /// distancia y un ángulo parecidos (con más margen cuanto más empinado se ve y más rayos se salta).
    /// Una cresta sigue abierta aunque le falten uno o dos rayos; y se empieza a contar donde no hay
    /// ninguna, así que tampoco se corta en el norte.
    static func link(_ silhouettes: [[Silhouette]], steps n: Int) -> [Chain] {
        guard n > 0, silhouettes.count == n else { return [] }
        // Se empieza justo después del tramo más largo sin siluetas
        var start = 0, longest = 0, run = 0
        for k in 0..<(2 * n) {
            if silhouettes[k % n].isEmpty {
                run += 1
                if run > longest, run <= n {
                    longest = run
                    start = (k + 1) % n
                }
            } else {
                run = 0
            }
        }
        if longest >= n { return [] }
        if longest == 0 {
            start = silhouettes.indices.min(by: { silhouettes[$0].count < silhouettes[$1].count }) ?? 0
        }
        let maxGap = 3 // de un punto al siguiente, como mucho dos rayos sin ella
        var chains: [Chain] = []
        var open: [Int] = []
        for bin in start..<(start + n) {
            var used = Set<Int>()
            var touched: [Int] = []
            for event in silhouettes[bin % n].sorted(by: { $0.distance < $1.distance }) {
                var best: (index: Int, cost: Double)?
                for c in open where !used.contains(c) {
                    guard let lastBin = chains[c].bins.last, let last = chains[c].points.last else { continue }
                    let gap = Double(bin - lastBin)
                    let maxDistance = (0.08 + 0.04 * gap) * last.distance + 150
                    let maxElevation = (0.8 + 0.04 * abs(last.elevation)) * (0.5 + 0.5 * gap)
                    let dd = abs(last.distance - event.distance), de = abs(last.elevation - event.elevation)
                    guard dd <= maxDistance, de <= maxElevation else { continue }
                    let cost = dd / maxDistance + de / maxElevation + 0.3 * (gap - 1)
                    if best == nil || cost < best!.cost { best = (c, cost) }
                }
                let index: Int
                if let best {
                    index = best.index
                    chains[index].bins.append(bin)
                    chains[index].points.append(event)
                } else {
                    chains.append(Chain(bins: [bin], points: [event]))
                    index = chains.count - 1
                }
                used.insert(index)
                touched.append(index)
            }
            // Siguen abiertas las que aún pueden continuar en el rayo siguiente
            open = touched + open.filter { !used.contains($0) && bin + 1 - (chains[$0].bins.last ?? bin) <= maxGap }
        }
        return chains
    }

    /// Deja solo las crestas que se leen bien: largas (al menos `minSpan` grados), separadas del
    /// horizonte (`skylineGap`) y entre sí (`ridgeGap`), y como mucho `layers` una encima de otra en
    /// cada dirección. Eligen primero las más importantes: largas, cercanas y con un valle hondo
    /// detrás. Donde una se pega a otra (o al horizonte) tres rayos o más, se corta; cada trozo que
    /// queda, suavizado.
    static func organize(_ chains: [Chain], skyline: [Double], steps n: Int, minSpan: Double = 3,
                         skylineGap: Double = 0.2, ridgeGap: Double = 0.3, layers: Int = 3,
                         limit: Int = 120) -> [[Panorama.RidgePoint]] {
        guard n > 0, skyline.count == n else { return [] }
        let step = 360 / Double(n)
        let minBins = max(2, Int((minSpan / step).rounded(.up)))
        func span(_ chain: Chain) -> Int { (chain.bins.last ?? 0) - (chain.bins.first ?? 0) }
        func importance(_ chain: Chain) -> Double {
            let mean = chain.points.reduce(0) { $0 + $1.distance } / Double(chain.points.count)
            let nearness = max(0, min(1, 1 - mean / 40_000))
            let depths = chain.points.map { $0.depth / max(1, $0.distance) }.sorted()
            let prominence = min(1, depths[depths.count / 2])
            return Double(span(chain)) * step * (0.35 + nearness) * (0.35 + prominence)
        }
        let ranked = chains.filter { $0.points.count >= 4 && span($0) >= minBins }
            .map { (chain: $0, importance: importance($0)) }
            .sorted { $0.importance > $1.importance }

        // Las crestas ya elegidas que pasan por cada rayo (su ángulo)
        var taken = [[Double]](repeating: [], count: n)
        var ridges: [[Panorama.RidgePoint]] = []
        for candidate in ranked {
            guard ridges.count < limit else { break }
            let chain = candidate.chain
            let keep = chain.bins.indices.map { i -> Bool in
                let k = chain.bins[i] % n, elevation = chain.points[i].elevation
                return skyline[k] - elevation >= skylineGap && taken[k].count < layers
                    && !taken[k].contains { abs($0 - elevation) < ridgeGap }
            }
            for piece in pieces(of: chain, keep: keep) where piece.points.count >= 4 && span(piece) >= minBins {
                // Ocupa sus rayos, también los que se salta
                for i in piece.bins.indices {
                    taken[piece.bins[i] % n].append(piece.points[i].elevation)
                    guard i + 1 < piece.bins.count else { continue }
                    let gap = piece.bins[i + 1] - piece.bins[i]
                    for g in stride(from: 1, to: gap, by: 1) {
                        let f = Double(g) / Double(gap)
                        taken[(piece.bins[i] + g) % n].append(piece.points[i].elevation * (1 - f) + piece.points[i + 1].elevation * f)
                    }
                }
                let elevations = smooth(piece.points.map(\.elevation), radius: 2, circular: false)
                ridges.append(piece.bins.indices.map { i in
                    Panorama.RidgePoint(azimuth: Sight.normalizedAzimuth(Double(piece.bins[i]) * step),
                                        elevation: elevations[i], distance: piece.points[i].distance)
                })
            }
        }
        return ridges
    }

    /// Parte una cresta donde se descartan tres puntos seguidos o más. Uno o dos sueltos se quedan (no
    /// se corta por un par de rayos) y los descartados de las puntas se quitan.
    static func pieces(of chain: Chain, keep: [Bool]) -> [Chain] {
        var pieces: [Chain] = []
        var current = Chain(), dropped = Chain()
        for i in chain.bins.indices {
            if keep[i] {
                if !current.bins.isEmpty {
                    current.bins += dropped.bins
                    current.points += dropped.points
                }
                dropped = Chain()
                current.bins.append(chain.bins[i])
                current.points.append(chain.points[i])
            } else {
                dropped.bins.append(chain.bins[i])
                dropped.points.append(chain.points[i])
                if dropped.bins.count >= 3, !current.bins.isEmpty {
                    pieces.append(current)
                    current = Chain()
                }
            }
        }
        if !current.bins.isEmpty { pieces.append(current) }
        return pieces
    }

    /// Media móvil con pesos en triángulo, `radius` puntos a cada lado. Circular: el último punto es
    /// vecino del primero; si no, en las puntas, con los que haya.
    static func smooth(_ values: [Double], radius: Int, circular: Bool) -> [Double] {
        let n = values.count
        guard radius > 0, n > 2 else { return values }
        return (0..<n).map { i in
            var sum = 0.0, weights = 0.0
            for k in -radius...radius {
                var j = i + k
                if circular {
                    j = ((j % n) + n) % n
                } else if j < 0 || j >= n {
                    continue
                }
                let w = Double(radius + 1 - abs(k))
                sum += values[j] * w
                weights += w
            }
            return sum / weights
        }
    }
}
