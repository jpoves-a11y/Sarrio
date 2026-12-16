import XCTest
@testable import SarrioKit

final class OutingNoticeTests: XCTestCase {
    private func outing(_ peaks: [String], sport: SportType = .hiking, km: Double? = 14.83, gain: Double? = 1249.6) -> OutingNotice.Outing {
        OutingNotice.Outing(sport: sport, distanceM: km.map { $0 * 1000 }, elevGainM: gain, peaks: peaks)
    }

    func testNothingToSay() {
        XCTAssertNil(OutingNotice(outings: []))
    }

    func testOneSummit() {
        XCTAssertEqual(
            OutingNotice(outings: [outing(["Aneto"])]),
            OutingNotice(title: "¡Cima! Aneto", body: "Senderismo · 14,8 km · +1.250 m · ya en tu biblioteca")
        )
    }

    func testSeveralSummits() {
        let notice = OutingNotice(outings: [outing(["Aneto", "Tempestades", "Maladeta"], sport: .mountaineering)])
        XCTAssertEqual(notice?.title, "¡3 cimas! Aneto, Tempestades y Maladeta")
        XCTAssertEqual(notice?.body, "Montañismo · 14,8 km · +1.250 m · ya en tu biblioteca")
    }

    func testOutingWithoutSummitsNorRoute() {
        XCTAssertEqual(
            OutingNotice(outings: [outing([], km: nil, gain: nil)]),
            OutingNotice(title: "Salida guardada en Sarrio", body: "Senderismo")
        )
        XCTAssertEqual(OutingNotice(outings: [outing([], km: 3, gain: 80)])?.body, "Senderismo · 3 km · +80 m")
    }

    func testSeveralOutingsMergeTheirSummits() {
        let notice = OutingNotice(outings: [outing(["Aneto", "Tempestades"]), outing(["Aneto", "Posets", "Perdiguero"])])
        XCTAssertEqual(notice?.title, "2 salidas guardadas en Sarrio")
        XCTAssertEqual(notice?.body, "Cimas: Aneto, Tempestades y 2 más")
        XCTAssertEqual(OutingNotice(outings: [outing([]), outing([])])?.body, "Ya están en tu biblioteca")
    }

    func testSpanishNumbers() {
        XCTAssertEqual(OutingNotice.decimal(0.5), "0,5")
        XCTAssertEqual(OutingNotice.decimal(12.04), "12")
        XCTAssertEqual(OutingNotice.decimal(1234.56), "1.234,6")
        XCTAssertEqual(OutingNotice.grouped(999), "999")
        XCTAssertEqual(OutingNotice.grouped(1000), "1.000")
        XCTAssertEqual(OutingNotice.grouped(1234567), "1.234.567")
    }
}
