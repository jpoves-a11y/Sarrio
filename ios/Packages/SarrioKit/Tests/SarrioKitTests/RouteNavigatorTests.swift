import Foundation
import Testing
@testable import SarrioKit

private let meter = 1 / 111_195.0
private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

/// Ida y vuelta: 3 km hacia el norte subiendo 600 m y vuelta por el mismo sitio.
private func outAndBack() -> [TrackPoint] {
    let up = (0 ... 30).map { i in TrackPoint(latitude: 42 + Double(i) * 100 * meter, longitude: 0.5, elevation: 1000 + Double(i) * 20) }
    return up + up.reversed().dropFirst()
}

/// Un punto a `north` m al norte del inicio y `east` m al este.
private func at(north: Double, east: Double = 0) -> (Double, Double) {
    (42 + north * meter, 0.5 + east * meter / cos(42 * .pi / 180))
}

@Suite struct RouteNavigatorTests {
    @Test func advancesAlongTheRoute() {
        var nav = RouteNavigator(points: outAndBack())
        #expect(abs(nav.totalDistance - 6_000) < 5)
        let (lat, lon) = at(north: 1_000, east: 5)
        let s = nav.update(latitude: lat, longitude: lon, accuracy: 10, time: t0)
        #expect(abs(s.distanceDone - 1_000) < 2)
        #expect(abs(s.distanceRemaining - 5_000) < 5)
        #expect(abs(s.gainRemaining - 400) < 1)
        #expect(abs(s.lossRemaining - 600) < 1)
        #expect(abs(s.distanceToRoute - 5) < 0.5)
        #expect(!s.offRoute && !s.arrived)
        #expect(abs(s.timeRemaining - RouteEstimate.mide(distance: 5_000, gain: 400, loss: 600)) < 60)
    }

    @Test func keepsTheDirectionOnAnOutAndBackRoute() {
        var nav = RouteNavigator(points: outAndBack())
        // Subiendo, de 200 en 200 m, hasta la vuelta
        for north in stride(from: 200.0, through: 3_000, by: 200) {
            let (lat, lon) = at(north: north)
            nav.update(latitude: lat, longitude: lon, accuracy: 5, time: t0)
        }
        #expect(abs(nav.state.distanceDone - 3_000) < 2)
        // Bajando: el mismo sitio que antes, pero ya en la vuelta
        for north in stride(from: 2_800.0, through: 1_000, by: -200) {
            let (lat, lon) = at(north: north)
            nav.update(latitude: lat, longitude: lon, accuracy: 5, time: t0)
        }
        #expect(abs(nav.state.distanceDone - 5_000) < 2)
        #expect(nav.state.gainRemaining < 1)
    }

    @Test func ignoresGPSJumpsButWarnsWhenReallyOffRoute() {
        var nav = RouteNavigator(points: outAndBack())
        let (lat, lon) = at(north: 500, east: 120)
        let (backLat, backLon) = at(north: 520)
        // Un salto de un momento: no avisa
        let jump = nav.update(latitude: lat, longitude: lon, accuracy: 10, time: t0)
        #expect(!jump.offRoute)
        let back = nav.update(latitude: backLat, longitude: backLon, accuracy: 10, time: t0.addingTimeInterval(5))
        #expect(!back.offRoute)
        // Lejos de verdad durante más de 25 s: avisa
        let away = nav.update(latitude: lat, longitude: lon, accuracy: 10, time: t0.addingTimeInterval(10))
        #expect(!away.offRoute)
        let stillAway = nav.update(latitude: lat, longitude: lon, accuracy: 10, time: t0.addingTimeInterval(40))
        #expect(stillAway.offRoute)
        // De vuelta en la ruta
        let returned = nav.update(latitude: backLat, longitude: backLon, accuracy: 10, time: t0.addingTimeInterval(50))
        #expect(!returned.offRoute)
    }

    @Test func ignoresInaccurateReadings() {
        var nav = RouteNavigator(points: outAndBack())
        let (lat, lon) = at(north: 2_000, east: 400)
        let s = nav.update(latitude: lat, longitude: lon, accuracy: 120, time: t0)
        #expect(s.distanceDone == 0)
        #expect(!s.offRoute)
    }

    @Test func detectsArrivalOnlyAtTheEnd() {
        var nav = RouteNavigator(points: outAndBack())
        // En la salida (que es también la llegada) no se da por llegado
        let (lat, lon) = at(north: 0)
        let r5 = nav.update(latitude: lat, longitude: lon, accuracy: 5, time: t0).arrived

        #expect(!r5)
        for north in stride(from: 300.0, through: 3_000, by: 300) {
            let p = at(north: north)
            nav.update(latitude: p.0, longitude: p.1, accuracy: 5, time: t0)
        }
        for north in stride(from: 2_700.0, through: 0, by: -300) {
            let p = at(north: north)
            nav.update(latitude: p.0, longitude: p.1, accuracy: 5, time: t0)
        }
        #expect(nav.state.arrived)
        #expect(nav.state.distanceRemaining < 1)
    }

    @Test func findsTheNextSummitAhead() {
        var nav = RouteNavigator(points: outAndBack())
        let top = GeoPoint(lat: 42 + 3_000 * meter, lon: 0.5)
        let shoulder = GeoPoint(lat: 42 + 1_000 * meter, lon: 0.5)
        let p = at(north: 1_500)
        nav.update(latitude: p.0, longitude: p.1, accuracy: 5, time: t0)
        let next = nav.upcoming([shoulder, top], location: { $0 })
        #expect(next?.item == top)
        #expect(abs((next?.distance ?? 0) - 1_500) < 2)
    }

    @Test func timedPointsFollowMIDE() {
        let points = outAndBack()
        let timed = RouteEstimate.timed(points, departure: t0)
        #expect(timed.first?.time == t0)
        let total = RouteEstimate(points: points).duration
        #expect(abs((timed.last?.time?.timeIntervalSince(t0) ?? 0) - total) < 1)
        #expect(zip(timed, timed.dropFirst()).allSatisfy { ($0.time ?? t0) <= ($1.time ?? t0) })
    }

    @Test func sunsetInJacaInJune() throws {
        let madrid = try #require(TimeZone(identifier: "Europe/Madrid"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = madrid
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 9)))
        let jaca = GeoPoint(lat: 42.57, lon: -0.55)
        let sunset = try #require(SunPosition.sunset(at: jaca, on: day, timeZone: madrid))
        let parts = calendar.dateComponents([.hour, .minute], from: sunset)
        #expect(parts.hour == 21 && (40 ... 55).contains(parts.minute ?? 0), "\(parts)")
        let sunrise = try #require(SunPosition.sunrise(at: jaca, on: day, timeZone: madrid))
        let rise = calendar.dateComponents([.hour, .minute], from: sunrise)
        #expect(rise.hour == 6 && (20 ... 40).contains(rise.minute ?? 0), "\(rise)")
    }
}

@Suite struct RouteRecordingTests {
    @Test func keepsGoodReadingsOnly() {
        var rec = RouteRecording(title: "Aneto", startedAt: t0)
        let first = rec.add(latitude: 42, longitude: 0.5, elevation: 1000, accuracy: 5, time: t0)
        // Poco preciso
        let inaccurate = rec.add(latitude: 42 + 50 * meter, longitude: 0.5, elevation: 1000, accuracy: 80, time: t0.addingTimeInterval(30))
        // Parado (ruido)
        let still = rec.add(latitude: 42 + 1 * meter, longitude: 0.5, elevation: 1000, accuracy: 5, time: t0.addingTimeInterval(40))
        // Un salto imposible: 2 km en 10 s
        let jump = rec.add(latitude: 42 + 2_000 * meter, longitude: 0.5, elevation: 1000, accuracy: 5, time: t0.addingTimeInterval(50))
        // Andando
        let walking = rec.add(latitude: 42 + 60 * meter, longitude: 0.5, elevation: 1010, accuracy: 5, time: t0.addingTimeInterval(60))
        #expect(first && walking)
        #expect(!inaccurate && !still && !jump)
        #expect(rec.points.count == 2)
        #expect(abs(rec.distance - 60) < 0.5)
        #expect(rec.duration == 60)
        #expect(rec.track.name == "Aneto")
    }

    @Test func survivesASaveAndLoad() throws {
        var rec = RouteRecording(routeId: "r1", title: "Aneto", startedAt: t0)
        rec.add(latitude: 42, longitude: 0.5, elevation: 1000, accuracy: 5, time: t0)
        rec.pausedDuration = 120
        let data = try JSONEncoder().encode(rec)
        #expect(try JSONDecoder().decode(RouteRecording.self, from: data) == rec)
    }
}
