import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Lo que un archivo cuenta de sí mismo, para saber si es una salida grabada o una ruta para hacer
/// (`TrackOrigin`).
public struct TrackClues: Sendable, Equatable {
    public enum Sensor: String, Sendable, Hashable, CaseIterable {
        case heartRate, cadence, power, temperature
    }

    public enum Kind: String, Sendable {
        /// Una actividad grabada (FIT y TCX lo dicen).
        case activity
        /// Un recorrido para seguir: curso de FIT o TCX, o una ruta GPX (`rte`).
        case course
    }

    /// La app o web que lo creó (el `creator` del GPX, el autor del TCX).
    public var creator: String?
    /// Los enlaces que trae (la ficha de la ruta en Wikiloc, Komoot…).
    public var links: [String] = []
    /// Datos de sensores en los puntos.
    public var sensors: Set<Sensor> = []
    public var kind: Kind?

    public init(creator: String? = nil, links: [String] = [], sensors: Set<Sensor> = [], kind: Kind? = nil) {
        self.creator = creator; self.links = links; self.sensors = sensors; self.kind = kind
    }
}

public struct ParsedTrack: Sendable {
    public var name: String?
    public var points: [TrackPoint]
    /// Deporte normalizado (`SportType`), si el archivo lo indica.
    public var sport: SportType?
    /// Lo que el archivo dice de dónde viene.
    public var clues: TrackClues

    public init(name: String? = nil, points: [TrackPoint], sport: SportType? = nil, clues: TrackClues = TrackClues()) {
        self.name = name
        self.points = points
        self.sport = sport
        self.clues = clues
    }

    public var startDate: Date? { points.first(where: { $0.time != nil })?.time }
    public var endDate: Date? { points.last(where: { $0.time != nil })?.time }

    public var duration: TimeInterval? {
        guard let start = startDate, let end = endDate, end > start else { return nil }
        return end.timeIntervalSince(start)
    }

    public var distance: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
    }

    /// Desnivel positivo con umbral de histéresis para filtrar ruido del GPS/barómetro.
    public func elevationGain(threshold: Double = 3) -> Double {
        var gain = 0.0
        var reference: Double?
        for e in points.compactMap(\.elevation) {
            guard let ref = reference else { reference = e; continue }
            if e - ref >= threshold { gain += e - ref; reference = e } else if ref - e >= threshold { reference = e }
        }
        return gain
    }
}

public enum TrackParseError: Error, Equatable {
    case invalidXML(String)
    case invalidFIT(String)
    case unsupportedFormat(String)
    case noPoints
}

/// Lee GPX 1.0/1.1 (`trkpt` y, si no hay, `rtept`).
public final class GPXParser: NSObject, XMLParserDelegate {
    private var points: [TrackPoint] = []
    private var routePoints: [TrackPoint] = []
    private var current: TrackPoint?
    private var currentIsRoute = false
    private var text = ""
    private var name: String?
    private var inTrackOrMetadata = false
    private var clues = TrackClues()

    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    public static func parse(data: Data) throws -> ParsedTrack {
        let delegate = GPXParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw TrackParseError.invalidXML(parser.parserError?.localizedDescription ?? "unknown")
        }
        let pts = delegate.points.isEmpty ? delegate.routePoints : delegate.points
        guard !pts.isEmpty else { throw TrackParseError.noPoints }
        var clues = delegate.clues
        // Solo una ruta (`rte`), sin track: un recorrido para seguir
        if delegate.points.isEmpty { clues.kind = .course }
        return ParsedTrack(name: delegate.name, points: pts, clues: clues)
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                       qualifiedName qName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch localName(elementName) {
        case "trkpt", "rtept":
            if let lat = attributes["lat"].flatMap(Double.init), let lon = attributes["lon"].flatMap(Double.init) {
                current = TrackPoint(latitude: lat, longitude: lon)
                currentIsRoute = localName(elementName) == "rtept"
            }
        case "trk", "metadata":
            inTrackOrMetadata = true
        case "gpx":
            clues.creator = attributes["creator"].flatMap { $0.isEmpty ? nil : $0 }
        case "link":
            if let href = attributes["href"], !href.isEmpty { clues.links.append(href) }
        // Sensores en las extensiones de cada punto (Garmin, Strava, Polar…)
        case "hr", "heartrate": clues.sensors.insert(.heartRate)
        case "cad", "cadence": clues.sensors.insert(.cadence)
        case "power", "PowerInWatts", "watts": clues.sensors.insert(.power)
        case "atemp", "wtemp", "temp", "temperature": clues.sensors.insert(.temperature)
        default: break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch localName(elementName) {
        case "ele": current?.elevation = Double(value)
        case "time":
            current?.time = Self.isoFormatter.date(from: value) ?? Self.isoFractional.date(from: value)
        case "name":
            if current == nil, inTrackOrMetadata, name == nil, !value.isEmpty { name = value }
        case "trkpt", "rtept":
            if let p = current { currentIsRoute ? routePoints.append(p) : points.append(p) }
            current = nil
        default: break
        }
        text = ""
    }

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }
}
