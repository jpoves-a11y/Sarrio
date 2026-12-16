import Foundation
import Testing
@testable import SarrioKit

/// Puntos sobre un meridiano: `step` metros entre ellos y las altitudes dadas.
private func line(_ elevations: [Double?], step: Double = 1_000, times: Bool = false) -> [TrackPoint] {
    let degreesPerMeter = 1 / 111_195.0
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    return elevations.enumerated().map { i, e in
        TrackPoint(latitude: 42 + Double(i) * step * degreesPerMeter, longitude: 0.5, elevation: e, time: times ? start.addingTimeInterval(Double(i) * 600) : nil)
    }
}

@Suite struct RouteEstimateTests {
    @Test func flatRouteIsDistanceAtFourKmPerHour() {
        let estimate = RouteEstimate(points: line(Array(repeating: 1000, count: 11)))
        #expect(abs(estimate.distance - 10_000) < 5)
        #expect(abs(estimate.duration - 2.5 * 3_600) < 10)
    }

    @Test func climbAddsHalfOfTheSmallerTime() {
        // 5 km y 1000 m de subida: vertical 2,5 h, horizontal 1,25 h → 2,5 + 0,625
        let estimate = RouteEstimate(points: line(stride(from: 1000.0, through: 2000, by: 200).map { $0 }))
        #expect(abs(estimate.elevationGain - 1000) < 0.1)
        #expect(estimate.elevationLoss == 0)
        #expect(abs(estimate.duration - 3.125 * 3_600) < 10)
    }

    @Test func descentIsFasterThanClimb() {
        let up = RouteEstimate(points: line([1000, 1600]))
        let down = RouteEstimate(points: line([1600, 1000]))
        #expect(down.elevationLoss == 600)
        #expect(down.duration < up.duration)
    }

    @Test func ignoresNoiseBelowThreshold() {
        let estimate = RouteEstimate(points: line([1000, 1002, 1000, 1002, 1000]))
        #expect(estimate.elevationGain == 0)
    }

    @Test func timeToReachAPointAlongTheRoute() throws {
        let points = line([1000, 1200, 1400, 1200, 1000])
        let top = points[2]
        let time = try #require(RouteEstimate.timeToReach(latitude: top.latitude, longitude: top.longitude, along: points))
        #expect(abs(time - RouteEstimate.mide(distance: 2_000, gain: 400, loss: 0)) < 10)
        #expect(time < RouteEstimate(points: points).duration)
    }

    @Test func suggestsPlannedWhenThereAreNoTimes() {
        #expect(TrackFile.suggestsPlanned(ParsedTrack(points: line([1000, 1100]))))
        #expect(!TrackFile.suggestsPlanned(ParsedTrack(points: line([1000, 1100], times: true)), now: Date(timeIntervalSince1970: 1_800_000_000)))
        // Fechas en el futuro: una ruta planificada
        #expect(TrackFile.suggestsPlanned(ParsedTrack(points: line([1000, 1100], times: true)), now: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(!TrackFile.suggestsPlanned(ParsedTrack(points: [])))
    }

    @Test func plannedUploadHasNoTimesAndKeepsPeaks() throws {
        let parsed = try GPXParser.parse(data: Data(contentsOf: #require(Bundle.module.url(forResource: "aneto", withExtension: "gpx", subdirectory: "Fixtures"))))
        let aneto = Peak(id: 1, name: "Aneto", ele: 3404, lat: 42.6311, lon: 0.6569)
        let summits = PeakDetector().detect(track: parsed.points, candidates: [aneto])
        let upload = PlannedRouteUpload(track: parsed, summits: summits, externalId: "file:x", title: nil)
        #expect(upload.peakIds == [1])
        #expect(upload.title == "Aneto desde La Besurta")
        #expect(upload.track.allSatisfy { $0.count == 3 })
        #expect(upload.sportType == "hiking")
        #expect(upload.elevGainM > 1000)
    }
}
