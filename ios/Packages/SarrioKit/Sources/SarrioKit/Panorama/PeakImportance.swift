import Foundation

/// Lo que destaca un pico a la vista, para decidir qué nombre sale cuando se solapan (el otro sale al
/// hacer zoom): la cumbre principal antes que su antecima (aislamiento), la altitud, lo que sobresale
/// desde donde estás (sobre el horizonte de alrededor y lo cerca que está) y si es tuyo. Un pico
/// cercano que domina la vista gana a uno lejano algo más alto.
public enum PeakImportance {
    public static func score(_ sighted: Panorama.SightedPeak, climbed: Bool = false) -> Double {
        let altitude = (sighted.peak.ele ?? 0) / 1_000
        // De 100 m (una antecima) a 30 km (una gran cumbre): hasta 1,9
        let isolation = 0.8 * log10(max(100, min(30_000, sighted.isolation)) / 100)
        // Lo que sobresale en tu vista: sobre el horizonte de alrededor, contra el cielo y de cerca
        let relief = min(1.5, sighted.relief / 4)
        let skyline = sighted.onSkyline ? 0.4 : 0
        let nearness = 0.6 * max(0, 1 - sighted.distance / 15_000)
        return altitude + isolation + relief + skyline + nearness + (climbed ? 0.8 : 0)
    }
}

/// Tu altitud, de lo más fiable a lo menos: en una cima, la oficial; si no, la del GPS cuando su
/// precisión vertical es buena (15 m o menos); si no, la del relieve en tu punto.
public enum AltitudeReading {
    public static func best(summit: Double?, gps: Double?, gpsVerticalAccuracy: Double?, terrain: Double?) -> Double? {
        if let summit { return summit }
        if let gps, let accuracy = gpsVerticalAccuracy, accuracy > 0, accuracy <= 15 { return gps }
        if let terrain { return terrain }
        if let gps, let accuracy = gpsVerticalAccuracy, accuracy > 0 { return gps }
        return nil
    }
}
