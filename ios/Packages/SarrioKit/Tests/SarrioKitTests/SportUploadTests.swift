import Testing
@testable import SarrioKit

@Suite struct SportUploadTests {
    /// 5 km en línea recta subiendo `gain` metros.
    private func track(gain: Double) -> [TrackPoint] {
        (0 ... 50).map { i in
            TrackPoint(latitude: 42 + Double(i) * 0.0009, longitude: 0.5, elevation: 1_000 + gain * Double(i) / 50)
        }
    }

    @Test func onlyMountainOutingsAreUploaded() {
        #expect(SportType.uploadable(.hiking, points: []) == .hiking)
        #expect(SportType.uploadable(.mountaineering, points: []) == .mountaineering)
        #expect(SportType.uploadable(.trailRunning, points: []) == .trailRunning)
        #expect(SportType.uploadable(.cycling, points: track(gain: 800)) == nil)
        #expect(SportType.uploadable(.walking, points: track(gain: 50)) == nil)
        // Una carrera llana no; con mucho desnivel, es trail
        #expect(SportType.uploadable(.running, points: track(gain: 40)) == nil)
        #expect(SportType.uploadable(.running, points: track(gain: 600)) == .trailRunning)
        #expect(SportType.uploadable(.running, points: [], distance: 8_000, elevationGain: 50) == nil)
        // Sin deporte conocido, se sube
        #expect(SportType.uploadable(nil, points: track(gain: 100)) == .other)
        #expect(SportType.uploadable(.other, points: []) == .other)
    }
}
