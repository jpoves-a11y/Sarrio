import Foundation
import Testing
@testable import SarrioKit

/// GPX de prueba: `count` puntos hacia el norte, cada `spacing` m y, si hay hora, cada `step` s.
private func gpx(creator: String, link: String? = nil, count: Int, spacing: Double, step: TimeInterval?,
                 start: Date = Date(timeIntervalSince1970: 1_797_327_202), extensions: String = "", route: Bool = false) -> Data {
    let iso = ISO8601DateFormatter()
    var body = ""
    for i in 0 ..< count {
        let lat = 42.0 + Double(i) * spacing / 111_195
        let time = step.map { "<time>\(iso.string(from: start.addingTimeInterval(Double(i) * $0)))</time>" } ?? ""
        let ext = extensions.isEmpty ? "" : "<extensions><gpxtpx:TrackPointExtension>\(extensions)</gpxtpx:TrackPointExtension></extensions>"
        let tag = route ? "rtept" : "trkpt"
        body += "<\(tag) lat=\"\(lat)\" lon=\"0.5\"><ele>\(1500 + i)</ele>\(time)\(ext)</\(tag)>\n"
    }
    let meta = link.map { "<metadata><link href=\"\($0)\"><text>Ruta</text></link></metadata>" } ?? ""
    let container = route ? "<rte>\(body)</rte>" : "<trk><name>Prueba</name><trkseg>\(body)</trkseg></trk>"
    return Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <gpx creator="\(creator)" version="1.1" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
    \(meta)\(container)
    </gpx>
    """.utf8)
}

@Suite struct TrackOriginTests {
    private let now = Date(timeIntervalSince1970: 1_797_508_800) // 17-12-2026

    @Test func wikilocRouteIsToDo() throws {
        // Como el GPX de Wikiloc del Moncayo: un punto cada 55 m y las horas estiradas (10 min entre puntos)
        let track = try TrackFile.parse(data: gpx(creator: "Wikiloc - https://www.wikiloc.com",
                                                  link: "https://www.wikiloc.com/hiking-trails/moncayo-1",
                                                  count: 60, spacing: 55, step: 640))
        #expect(track.clues.creator == "Wikiloc - https://www.wikiloc.com")
        #expect(track.clues.links == ["https://www.wikiloc.com/hiking-trails/moncayo-1"])
        let reading = TrackOrigin.read(track, now: now)
        #expect(reading.verdict == .planned)
        #expect(reading.reason == .impossibleSpeed)
        #expect(reading.site == "Wikiloc")
        #expect((reading.averageSpeed ?? 0) < 0.5)
    }

    @Test func recordedOutingIsDone() throws {
        // Como el de Strava: un punto por segundo a unos 2,9 km/h, con la temperatura del reloj
        let track = try TrackFile.parse(data: gpx(creator: "StravaGPX", count: 600, spacing: 0.8, step: 1,
                                                  extensions: "<gpxtpx:atemp>25</gpxtpx:atemp>"))
        #expect(track.clues.sensors == [.temperature])
        let reading = TrackOrigin.read(track, now: now)
        #expect(reading.verdict == .done)
        #expect(reading.reason == .sensors)
        #expect(reading.interval == 1)
        // Sin sensores, también: grabada cada segundo a ritmo de andar
        let plain = try TrackFile.parse(data: gpx(creator: "StravaGPX", count: 600, spacing: 0.8, step: 1))
        #expect(TrackOrigin.read(plain, now: now).verdict == .done)
        #expect(TrackOrigin.read(plain, now: now).reason == .recorded)
    }

    @Test func plannersAndCoursesAreToDo() throws {
        // Sin horas (Komoot, rutas de Strava, planificadores)
        let komoot = try TrackFile.parse(data: gpx(creator: "https://www.komoot.de", count: 50, spacing: 40, step: nil))
        let reading = TrackOrigin.read(komoot, now: now)
        #expect(reading.verdict == .planned)
        #expect(reading.reason == .noTimes)
        #expect(reading.site == "Komoot")
        // Solo una ruta (rte), aunque lleve horas
        let route = try TrackFile.parse(data: gpx(creator: "OsmAnd", count: 50, spacing: 5, step: 5, route: true))
        #expect(route.clues.kind == .course)
        #expect(TrackOrigin.read(route, now: now).verdict == .planned)
        // Con fecha del futuro
        let future = try TrackFile.parse(data: gpx(creator: "Planificador", count: 300, spacing: 3, step: 3,
                                                   start: now.addingTimeInterval(7 * 86_400)))
        #expect(TrackOrigin.read(future, now: now).reason == .future)
        // De una web de rutas con horas creíbles: para hacer igual
        let alltrails = try TrackFile.parse(data: gpx(creator: "AllTrails", count: 300, spacing: 5, step: 5))
        #expect(TrackOrigin.read(alltrails, now: now).verdict == .planned)
        #expect(TrackOrigin.read(alltrails, now: now).reason == .routeSite)
    }

    @Test func sparseTimesAreUnsure() throws {
        // Un punto por minuto, sin sensores ni web: no se sabe, se pregunta
        let track = try TrackFile.parse(data: gpx(creator: "Desconocido", count: 120, spacing: 70, step: 60))
        #expect(TrackOrigin.read(track, now: now).verdict == .unsure)
    }

    @Test func tcxCoursesAndActivities() throws {
        func tcx(_ body: String) -> Data {
            Data(#"<?xml version="1.0"?><TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">"#.utf8)
                + Data(body.utf8) + Data("</TrainingCenterDatabase>".utf8)
        }
        let points = (0 ..< 120).map { i in
            "<Trackpoint><Time>2026-12-15T09:\(String(format: "%02d", i / 60)):\(String(format: "%02d", i % 60))Z</Time><Position><LatitudeDegrees>\(42 + Double(i) * 0.00001)</LatitudeDegrees><LongitudeDegrees>0.5</LongitudeDegrees></Position><HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>"
        }.joined()
        let activity = try TrackFile.parse(data: tcx("<Activities><Activity Sport=\"Other\"><Lap><Track>\(points)</Track></Lap></Activity></Activities>"))
        #expect(activity.clues.kind == .activity)
        #expect(activity.clues.sensors == [.heartRate])
        #expect(TrackOrigin.read(activity, now: now).verdict == .done)
        let course = try TrackFile.parse(data: tcx("<Courses><Course><Name>Aneto</Name><Track>\(points)</Track></Course></Courses>"))
        #expect(course.clues.kind == .course)
        #expect(TrackOrigin.read(course, now: now).verdict == .planned)
    }
}
