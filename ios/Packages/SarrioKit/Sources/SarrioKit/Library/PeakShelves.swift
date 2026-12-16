import Foundation

/// Los estantes de «Tus picos» (pestaña Cumbres): los picos subidos agrupados por cordillera, por
/// altitud o por año, cada estante con su resumen (picos, ascensiones y la más alta).
public enum PeakShelves {
    public enum Grouping: String, Sendable, CaseIterable, Identifiable {
        case range, altitude, year
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .range: "Cordillera"
            case .altitude: "Altitud"
            case .year: "Año"
            }
        }
    }

    /// El orden dentro de cada estante.
    public enum Order: String, Sendable, CaseIterable, Identifiable {
        case altitude, recent, name
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .altitude: "Más altas"
            case .recent: "Más recientes"
            case .name: "Nombre"
            }
        }
    }

    /// Un pico con las fechas de sus ascensiones (en cualquier orden).
    public struct Item: Sendable, Hashable, Identifiable {
        public var id: Int64
        public var name: String
        public var ele: Double?
        public var range: String?
        public var lon: Double
        public var ascents: [Date]

        public init(id: Int64, name: String, ele: Double?, range: String?, lon: Double, ascents: [Date]) {
            self.id = id
            self.name = name
            self.ele = ele
            self.range = range
            self.lon = lon
            self.ascents = ascents
        }

        public var lastAscent: Date { ascents.max() ?? .distantPast }
    }

    public struct Shelf: Sendable, Hashable, Identifiable {
        /// Estable entre sesiones (para recordar si estaba plegado): «range:Pirineos», «altitude:3000»…
        public var id: String
        public var title: String
        /// En el orden elegido. Por año, cada pico lleva solo sus ascensiones de ese año.
        public var items: [Item]

        public var peakCount: Int { items.count }
        public var ascentCount: Int { items.reduce(0) { $0 + $1.ascents.count } }
        public var highest: Double? { items.compactMap(\.ele).max() }
    }

    /// El estante de los picos sin cordillera conocida (siempre el último).
    public static let otherRanges = "Otras zonas"

    /// Las franjas de altitud, de la más alta a la más baja.
    static let bands: [(floor: Double, id: String, title: String)] = [
        (4_000, "4000", "Cuatromiles"),
        (3_000, "3000", "Tresmiles"),
        (2_000, "2000", "Dosmiles"),
        (-.infinity, "0", "Menos de 2.000"),
    ]

    public static func shelves(_ items: [Item], by grouping: Grouping, order: Order, calendar: Calendar = .current) -> [Shelf] {
        let unsorted: [Shelf]
        switch grouping {
        case .range: unsorted = byRange(items)
        case .altitude: unsorted = byAltitude(items)
        case .year: unsorted = byYear(items, calendar: calendar)
        }
        return unsorted.map { shelf in
            var sorted = shelf
            sorted.items = sort(shelf.items, by: order)
            return sorted
        }
    }

    // MARK: Agrupar

    /// Una por cordillera, de la que tiene más picos a la que menos (si empatan, la más alta), y
    /// «Otras zonas» al final.
    private static func byRange(_ items: [Item]) -> [Shelf] {
        var groups: [String: [Item]] = [:]
        var others: [Item] = []
        for item in items {
            let name = item.range?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if name.isEmpty { others.append(item) } else { groups[name, default: []].append(item) }
        }
        var shelves = groups.map { Shelf(id: "range:\($0.key)", title: $0.key, items: $0.value) }
        shelves.sort { a, b in
            if a.peakCount != b.peakCount { return a.peakCount > b.peakCount }
            if (a.highest ?? 0) != (b.highest ?? 0) { return (a.highest ?? 0) > (b.highest ?? 0) }
            return a.title < b.title
        }
        if !others.isEmpty { shelves.append(Shelf(id: "range:", title: otherRanges, items: others)) }
        return shelves
    }

    /// Cuatromiles, tresmiles, dosmiles y por debajo de 2.000 m (y los que no tienen altitud, al final).
    private static func byAltitude(_ items: [Item]) -> [Shelf] {
        var shelves = bands.compactMap { band -> Shelf? in
            let upper = bands.last { $0.floor > band.floor }?.floor ?? .infinity
            let inside = items.filter { item in
                guard let ele = item.ele else { return false }
                return ele >= band.floor && ele < upper
            }
            return inside.isEmpty ? nil : Shelf(id: "altitude:\(band.id)", title: band.title, items: inside)
        }
        let unknown = items.filter { $0.ele == nil }
        if !unknown.isEmpty { shelves.append(Shelf(id: "altitude:none", title: "Sin altitud", items: unknown)) }
        return shelves
    }

    /// Una por año, la más reciente primero. Un pico subido en dos años sale en los dos, cada vez con
    /// sus ascensiones de ese año.
    private static func byYear(_ items: [Item], calendar: Calendar) -> [Shelf] {
        var years: [Int: [Item]] = [:]
        for item in items {
            let byYear = Dictionary(grouping: item.ascents) { calendar.component(.year, from: $0) }
            for (year, dates) in byYear {
                var copy = item
                copy.ascents = dates
                years[year, default: []].append(copy)
            }
        }
        return years.keys.sorted(by: >).map { year in
            Shelf(id: "year:\(year)", title: String(year), items: years[year] ?? [])
        }
    }

    // MARK: Ordenar

    static func sort(_ items: [Item], by order: Order) -> [Item] {
        items.sorted { a, b in
            switch order {
            case .altitude:
                if a.ele != b.ele { return (a.ele ?? -.infinity) > (b.ele ?? -.infinity) }
            case .recent:
                if a.lastAscent != b.lastAscent { return a.lastAscent > b.lastAscent }
            case .name:
                break
            }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id < b.id
        }
    }
}

/// La silueta de un estante: sus picos de oeste a este, cada uno a su altura, como una sierra vista
/// de lado. En 0…1 (x a lo ancho, y hacia arriba).
public enum ShelfSilhouette {
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// Las cimas de la silueta, de oeste a este: como mucho `maxPeaks` (las más altas). La más alta
    /// llega a 1 y la más baja a `minHeight`; sin diferencias de altitud, todas a 1.
    public static func summits(_ peaks: [(ele: Double?, lon: Double)], maxPeaks: Int = 24, minHeight: Double = 0.3) -> [Point] {
        guard !peaks.isEmpty, maxPeaks > 0 else { return [] }
        let known = peaks.compactMap(\.ele)
        let lowest = known.min() ?? 0
        let chosen = peaks
            .map { (ele: $0.ele ?? lowest, lon: $0.lon) }
            .sorted { $0.ele > $1.ele }
            .prefix(maxPeaks)
            .sorted { $0.lon < $1.lon }
        let lo = chosen.map(\.ele).min() ?? 0, hi = chosen.map(\.ele).max() ?? 0
        let count = Double(chosen.count)
        return chosen.enumerated().map { index, peak in
            let height = hi - lo < 1 ? 1 : minHeight + (1 - minHeight) * (peak.ele - lo) / (hi - lo)
            return Point(x: (Double(index) + 0.5) / count, y: height)
        }
    }

    /// La línea entera: sale del suelo a la izquierda, sube a cada cima, baja a un valle entre cada
    /// dos (al `valley` de la más baja de las dos) y vuelve al suelo a la derecha.
    public static func outline(_ peaks: [(ele: Double?, lon: Double)], maxPeaks: Int = 24, minHeight: Double = 0.3,
                               valley: Double = 0.42) -> [Point] {
        let tops = summits(peaks, maxPeaks: maxPeaks, minHeight: minHeight)
        guard !tops.isEmpty else { return [] }
        var points = [Point(x: 0, y: 0)]
        for (index, top) in tops.enumerated() {
            if index > 0 {
                let previous = tops[index - 1]
                points.append(Point(x: (previous.x + top.x) / 2, y: min(previous.y, top.y) * valley))
            }
            points.append(top)
        }
        points.append(Point(x: 1, y: 0))
        return points
    }
}
