import Foundation
import Testing
@testable import SarrioKit

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: 9))!
}

private func peak(_ id: Int64, _ name: String, _ ele: Double?, _ range: String?, lon: Double = 0, _ dates: [Date]) -> PeakShelves.Item {
    PeakShelves.Item(id: id, name: name, ele: ele, range: range, lon: lon, ascents: dates)
}

/// Pirineos (3), Picos de Europa (2), uno sin cordillera y uno con la cordillera en blanco.
private let library: [PeakShelves.Item] = [
    peak(1, "Aneto", 3_404, "Pirineos", lon: 0.65, [day(2026, 7, 20), day(2025, 8, 2)]),
    peak(2, "Tuca de Paderna", 2_689, "Pirineos", lon: 0.62, [day(2026, 6, 1)]),
    peak(3, "Posets", 3_375, "Pirineos", lon: 0.43, [day(2024, 9, 14)]),
    peak(4, "Torre de Cerredo", 2_648, "Picos de Europa", lon: -4.85, [day(2025, 7, 10)]),
    peak(5, "Peña Santa", 2_596, "Picos de Europa", lon: -4.99, [day(2025, 7, 11)]),
    peak(6, "Moncayo", 2_314, nil, lon: -1.83, [day(2026, 3, 8)]),
    peak(7, "Bola del Mundo", 2_258, "  ", lon: -4.0, [day(2023, 1, 2)]),
]

@Suite struct PeakShelvesTests {
    @Test func groupsByRangeWithTheOthersLast() {
        let shelves = PeakShelves.shelves(library, by: .range, order: .altitude, calendar: utc)
        #expect(shelves.map(\.title) == ["Pirineos", "Picos de Europa", PeakShelves.otherRanges])
        #expect(shelves[0].items.map(\.name) == ["Aneto", "Posets", "Tuca de Paderna"])
        #expect(shelves[0].peakCount == 3)
        #expect(shelves[0].ascentCount == 4)
        #expect(shelves[0].highest == 3_404)
        // Sin cordillera y en blanco, juntos al final
        #expect(Set(shelves[2].items.map(\.id)) == [6, 7])
        // Ids estables para recordar si están plegados
        #expect(shelves.map(\.id) == ["range:Pirineos", "range:Picos de Europa", "range:"])
    }

    @Test func tiedRangesPutTheHighestFirst() {
        let items = [
            peak(1, "Mulhacén", 3_479, "Sierra Nevada", [day(2026, 1, 1)]),
            peak(2, "Torre de Cerredo", 2_648, "Picos de Europa", [day(2026, 1, 1)]),
        ]
        let shelves = PeakShelves.shelves(items, by: .range, order: .altitude, calendar: utc)
        #expect(shelves.map(\.title) == ["Sierra Nevada", "Picos de Europa"])
    }

    @Test func groupsByAltitudeBands() {
        var items = library
        items.append(peak(8, "Mont Blanc", 4_806, "Alpes", [day(2022, 7, 1)]))
        items.append(peak(9, "Sin datos", nil, nil, [day(2022, 7, 2)]))
        items.append(peak(10, "Pico Bajo", 1_850, nil, [day(2022, 7, 3)]))
        items.append(peak(11, "Justo tresmil", 3_000, "Pirineos", [day(2022, 7, 4)]))
        let shelves = PeakShelves.shelves(items, by: .altitude, order: .altitude, calendar: utc)
        #expect(shelves.map(\.title) == ["Cuatromiles", "Tresmiles", "Dosmiles", "Menos de 2.000", "Sin altitud"])
        #expect(shelves[1].items.map(\.name) == ["Aneto", "Posets", "Justo tresmil"])
        #expect(shelves[3].items.map(\.id) == [10])
        #expect(shelves[4].items.map(\.id) == [9])
        // Sin franjas vacías: sin cuatromiles, empieza en los tresmiles
        let plain = PeakShelves.shelves(library, by: .altitude, order: .altitude, calendar: utc)
        #expect(plain.first?.title == "Tresmiles")
        #expect(!plain.contains { $0.title == "Sin altitud" })
    }

    @Test func groupsByYearSplittingPeaksClimbedInSeveralYears() {
        let shelves = PeakShelves.shelves(library, by: .year, order: .recent, calendar: utc)
        #expect(shelves.map(\.title) == ["2026", "2025", "2024", "2023"])
        let y2026 = shelves[0]
        #expect(y2026.items.map(\.name) == ["Aneto", "Tuca de Paderna", "Moncayo"])
        // El Aneto sale en 2026 y en 2025, cada vez con su ascensión de ese año
        #expect(y2026.items.first { $0.id == 1 }?.ascents == [day(2026, 7, 20)])
        #expect(shelves[1].items.first { $0.id == 1 }?.ascents == [day(2025, 8, 2)])
        #expect(shelves.map(\.ascentCount).reduce(0, +) == library.map(\.ascents.count).reduce(0, +))
        #expect(shelves[0].id == "year:2026")
    }

    @Test func sortsInsideEachShelf() {
        let pirineos = library.filter { $0.range == "Pirineos" }
        let byName = PeakShelves.shelves(pirineos, by: .range, order: .name, calendar: utc)[0].items.map(\.name)
        #expect(byName == ["Aneto", "Posets", "Tuca de Paderna"])
        let recent = PeakShelves.shelves(pirineos, by: .range, order: .recent, calendar: utc)[0].items.map(\.name)
        #expect(recent == ["Aneto", "Tuca de Paderna", "Posets"])
    }

    @Test func emptyLibraryHasNoShelves() {
        for grouping in PeakShelves.Grouping.allCases {
            #expect(PeakShelves.shelves([], by: grouping, order: .altitude, calendar: utc).isEmpty)
        }
    }
}

@Suite struct ShelfSilhouetteTests {
    @Test func runsWestToEastWithTheHighestOnTop() {
        let peaks: [(ele: Double?, lon: Double)] = [(3_404, 0.65), (3_375, 0.43), (2_689, 0.62), (3_355, 0.03)]
        let tops = ShelfSilhouette.summits(peaks)
        #expect(tops.count == 4)
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $0.x < $1.x })
        // De oeste a este: Monte Perdido (0,03), Posets (0,43), Paderna (0,62), Aneto (0,65)
        #expect(tops.last?.y == 1)
        #expect(abs((tops[2].y) - 0.3) < 1e-9)
        #expect(tops.allSatisfy { $0.y >= 0.3 && $0.y <= 1 })
    }

    @Test func outlineStartsAndEndsOnTheGround() {
        let peaks: [(ele: Double?, lon: Double)] = [(2_000, 1), (3_000, 2), (2_500, 3)]
        let line = ShelfSilhouette.outline(peaks)
        #expect(line.first == ShelfSilhouette.Point(x: 0, y: 0))
        #expect(line.last == ShelfSilhouette.Point(x: 1, y: 0))
        #expect(zip(line, line.dropFirst()).allSatisfy { $0.x < $1.x })
        // Tres cimas y dos valles entre ellas, más bajos que sus vecinas
        #expect(line.count == 2 + 3 + 2)
        #expect(line[2].y < min(line[1].y, line[3].y))
    }

    @Test func keepsOnlyTheHighestWhenThereAreMany() {
        let peaks: [(ele: Double?, lon: Double)] = (0..<30).map { (Double(2_000 + $0 * 10), Double($0)) }
        let tops = ShelfSilhouette.summits(peaks, maxPeaks: 24)
        #expect(tops.count == 24)
        // Las 6 más bajas (las del oeste) se quedan fuera: la primera es la de 2.060 m, a 0,3
        #expect(abs(tops[0].y - 0.3) < 1e-9)
        #expect(tops.last?.y == 1)
    }

    @Test func aSinglePeakOrEqualHeightsSitAtTheTop() {
        #expect(ShelfSilhouette.summits([(3_404, 0.6)]) == [ShelfSilhouette.Point(x: 0.5, y: 1)])
        let equal = ShelfSilhouette.summits([(3_000, 0), (3_000, 1), (nil, 2)])
        #expect(equal.allSatisfy { $0.y == 1 })
        #expect(ShelfSilhouette.outline([]).isEmpty)
    }
}
