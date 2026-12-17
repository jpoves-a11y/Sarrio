import Foundation

/// ¿Una salida que has hecho o una ruta para hacer? Lo que el archivo dice de sí mismo y cómo son sus
/// horas.
///
/// Los dos casos de referencia: un GPX de Wikiloc (horas estiradas a 0,3 km/h de media y un punto
/// cada 55 m) y uno de Strava grabado por el reloj (un punto por segundo, a 2,8 km/h, con temperatura).
public enum TrackOrigin {
    public enum Verdict: String, Sendable {
        /// Una salida grabada: va a tu biblioteca.
        case done
        /// Una ruta para hacer: va a Por hacer.
        case planned
        /// No está claro: se pregunta.
        case unsure
    }

    /// Por qué se decide así (lo que se ve en el archivo).
    public enum Reason: Sendable, Equatable {
        case noTimes
        case course
        case impossibleSpeed
        case future
        case sensors
        case routeSite
        case activityFile
        case recorded
        case none
    }

    /// Lo que se ha visto, para decidir y para contarlo.
    public struct Reading: Sendable, Equatable {
        public var verdict: Verdict
        public var reason: Reason
        /// La web o app de rutas de la que viene (Wikiloc, Komoot…), si lo dice el archivo.
        public var site: String?
        public var pointCount: Int
        /// Distancia mediana entre puntos (m).
        public var pointSpacing: Double
        public var distance: Double
        /// Del primer al último punto con hora.
        public var duration: TimeInterval?
        /// Velocidad media en todo ese tiempo (km/h).
        public var averageSpeed: Double?
        /// Segundos entre puntos (mediana).
        public var interval: TimeInterval?
        public var sensors: Set<TrackClues.Sensor>
        public var start: Date?
    }

    /// Webs y apps de rutas para hacer (se buscan en el creador del archivo y en sus enlaces).
    static let routeSites: [(match: String, name: String)] = [
        ("wikiloc", "Wikiloc"), ("komoot", "Komoot"), ("alltrails", "AllTrails"), ("outdooractive", "Outdooractive"),
        ("gaiagps", "Gaia GPS"), ("mapy.cz", "Mapy.com"), ("mapy.com", "Mapy.com"), ("openrunner", "Openrunner"),
        ("plotaroute", "Plotaroute"), ("ridewithgps", "Ride with GPS"), ("caltopo", "CalTopo"), ("visorando", "Visorando"),
        ("trailforks", "Trailforks"), ("bikemap", "Bikemap"), ("routeyou", "RouteYou"), ("viewranger", "ViewRanger"),
        ("onthegomap", "On The Go Map"), ("footpath", "Footpath"), ("utagawavtt", "UtagawaVTT"),
    ]

    /// Lo más lento y lo más rápido que tiene sentido de media en una salida (km/h).
    static let plausibleSpeed = 0.5 ... 60.0
    /// Una grabación de verdad: un punto cada pocos segundos (los relojes con grabación inteligente
    /// llegan a unos 30 s).
    static let recordingInterval: TimeInterval = 30

    public static func read(_ track: ParsedTrack, now: Date = Date()) -> Reading {
        let points = track.points
        let gaps = zip(points, points.dropFirst()).map { Geo.distance($0.0, $0.1) }
        let distance = gaps.reduce(0, +)
        let times = points.compactMap(\.time)
        var intervals: [TimeInterval] = []
        for (a, b) in zip(times, times.dropFirst()) where b > a { intervals.append(b.timeIntervalSince(a)) }
        let duration: TimeInterval? = times.count >= 2 ? times[times.count - 1].timeIntervalSince(times[0]) : nil
        let speed: Double? = duration.flatMap { $0 > 60 ? distance / $0 * 3.6 : nil }
        let interval = median(intervals)
        let haystack = ([track.clues.creator ?? ""] + track.clues.links).joined(separator: " ").lowercased()
        let site = routeSites.first { haystack.contains($0.match) }?.name

        let hasTimes = times.count * 2 >= points.count && times.count >= 2
        let (verdict, reason): (Verdict, Reason) = {
            if !hasTimes { return (.planned, .noTimes) }
            if track.clues.kind == .course { return (.planned, .course) }
            if let speed, distance > 1_000, !plausibleSpeed.contains(speed) { return (.planned, .impossibleSpeed) }
            if let start = times.first, start > now.addingTimeInterval(3_600) { return (.planned, .future) }
            if !track.clues.sensors.isEmpty { return (.done, .sensors) }
            if site != nil { return (.planned, .routeSite) }
            if track.clues.kind == .activity { return (.done, .activityFile) }
            if let interval, interval <= recordingInterval, let speed, plausibleSpeed.contains(speed) { return (.done, .recorded) }
            return (.unsure, .none)
        }()
        return Reading(verdict: verdict, reason: reason, site: site, pointCount: points.count,
                       pointSpacing: median(gaps) ?? 0, distance: distance, duration: duration, averageSpeed: speed,
                       interval: interval, sensors: track.clues.sensors, start: times.first)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
