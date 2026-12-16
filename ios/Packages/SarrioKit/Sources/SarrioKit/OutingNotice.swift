import Foundation

/// Texto de la notificación que avisa de salidas subidas solas (de Polar, sin abrir la app).
public struct OutingNotice: Equatable, Sendable {
    public var title: String
    public var body: String

    /// Una salida nueva: su deporte, cifras y las cumbres que se han detectado.
    public struct Outing: Sendable {
        public var sport: SportType
        public var distanceM: Double?
        public var elevGainM: Double?
        public var peaks: [String]

        public init(sport: SportType, distanceM: Double?, elevGainM: Double?, peaks: [String]) {
            self.sport = sport
            self.distanceM = distanceM
            self.elevGainM = elevGainM
            self.peaks = peaks
        }
    }

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    /// `nil` si no hay ninguna salida.
    public init?(outings: [Outing]) {
        guard let first = outings.first else { return nil }
        var seen = Set<String>()
        let peaks = outings.flatMap(\.peaks).filter { seen.insert($0).inserted }

        if outings.count == 1 {
            let figures = Self.figures(first)
            if peaks.isEmpty {
                title = "Salida guardada en Sarrio"
                body = figures
            } else {
                title = peaks.count == 1 ? "¡Cima! \(peaks[0])" : "¡\(peaks.count) cimas! \(Self.list(peaks))"
                body = "\(figures) · ya en tu biblioteca"
            }
        } else {
            title = "\(outings.count) salidas guardadas en Sarrio"
            body = peaks.isEmpty ? "Ya están en tu biblioteca" : "Cimas: \(Self.list(peaks))"
        }
    }

    /// «Senderismo · 14,8 km · +1.250 m»
    static func figures(_ outing: Outing) -> String {
        var parts = [outing.sport.title]
        if let d = outing.distanceM, d >= 100 { parts.append("\(decimal(d / 1000)) km") }
        if let e = outing.elevGainM, e >= 1 { parts.append("+\(grouped(Int(e.rounded()))) m") }
        return parts.joined(separator: " · ")
    }

    /// «Aneto», «Aneto y Tempestades», «Aneto, Tempestades y Maladeta», «Aneto, Tempestades y 3 más»
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2, 3: return names.dropLast().joined(separator: ", ") + " y " + names[names.count - 1]
        default: return names.prefix(2).joined(separator: ", ") + " y \(names.count - 2) más"
        }
    }

    /// Una cifra decimal en español (coma), sin ceros de más: 14,8 · 3 · 0,5
    static func decimal(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        let whole = grouped(tenths / 10)
        return tenths % 10 == 0 ? whole : "\(whole),\(tenths % 10)"
    }

    /// Miles con punto (1.250)
    static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        guard digits.count > 3 else { return value < 0 ? "-\(digits)" : digits }
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(".") }
            out.append(c)
        }
        return value < 0 ? "-\(out)" : out
    }
}
