import Foundation

/// Junta en el tiempo las medidas de la calibración automática (`SkylineAligner.Measurement`): el
/// giro de la brújula y el desfase vertical apenas cambian mientras ARKit sigue al móvil, así que cada
/// medida afina lo que ya se sabía según lo fiable que sea, y lo que se sabe se va desdibujando poco a
/// poco (la deriva). Una medida suelta que no encaja con lo que se sabe se descarta; si tres seguidas
/// coinciden entre sí, es que algo ha cambiado (la brújula o ARKit) y se aceptan. Con el horizonte
/// plano solo se afina el desfase.
public struct CalibrationFilter: Sendable {
    public enum State: Sendable, Equatable {
        /// Aún sin encajar
        case searching
        /// Encajado: el giro se sabe con menos de medio grado
        case locked
        /// Lo que se ve es demasiado plano para saber el giro
        case flat
        /// Hace rato que no hay una medida buena
        case unclear
    }

    public private(set) var heading = 0.0
    public private(set) var pitch = 0.0
    public private(set) var headingSigma = Double.infinity
    public private(set) var pitchSigma = Double.infinity

    /// Deriva (grados por raíz de segundo) y calidad mínima de una medida.
    public var headingDrift = 0.08
    public var pitchDrift = 0.05
    public var minimumQuality = 0.2
    /// Por debajo de esta incertidumbre del giro, encajado.
    public var lockedSigma = 0.5

    private var clock: Double?
    private var started: Double?
    private var lastAccepted: Double?
    private var lastFlat: Double?
    private var suspects: [SkylineAligner.Measurement] = []
    private var pitchSuspects: [Double] = []

    public init() {}

    public mutating func reset() {
        self = CalibrationFilter()
    }

    /// Pasa el tiempo: lo que se sabe se desdibuja un poco.
    public mutating func advance(to now: Double) {
        if started == nil { started = now }
        if let clock, now > clock {
            let dt = now - clock
            if headingSigma.isFinite { headingSigma = (headingSigma * headingSigma + headingDrift * headingDrift * dt).squareRoot() }
            if pitchSigma.isFinite { pitchSigma = (pitchSigma * pitchSigma + pitchDrift * pitchDrift * dt).squareRoot() }
        }
        clock = max(clock ?? now, now)
    }

    /// Añade una medida. True si se ha usado.
    @discardableResult
    public mutating func update(with m: SkylineAligner.Measurement, at now: Double) -> Bool {
        advance(to: now)
        guard m.quality >= minimumQuality, m.pitchSigma.isFinite else { return false }
        if !m.headingObservable { lastFlat = now }

        if m.headingObservable {
            if headingSigma.isFinite {
                let innovation = m.heading - heading
                let s = headingSigma * headingSigma + m.headingSigma * m.headingSigma
                if innovation * innovation / s > 9, abs(innovation) > 0.4 {
                    // No encaja con lo que se sabe: ¿se repite?
                    suspects.append(m)
                    if suspects.count > 3 { suspects.removeFirst(suspects.count - 3) }
                    guard suspects.count == 3, Self.agree(suspects) else { return false }
                    let n = Double(suspects.count)
                    heading = suspects.reduce(0) { $0 + $1.heading } / n
                    pitch = suspects.reduce(0) { $0 + $1.pitch } / n
                    headingSigma = max(0.05, suspects.map(\.headingSigma).max() ?? 0.5)
                    pitchSigma = max(0.03, suspects.map(\.pitchSigma).max() ?? 0.5)
                    suspects = []
                    lastAccepted = now
                    return true
                }
                let k = headingSigma * headingSigma / s
                heading += k * innovation
                headingSigma = max(0.02, (1 - k).squareRoot() * headingSigma)
            } else {
                heading = m.heading
                headingSigma = max(0.05, m.headingSigma)
            }
            suspects = []
        }

        if pitchSigma.isFinite {
            let innovation = m.pitch - pitch
            let s = pitchSigma * pitchSigma + m.pitchSigma * m.pitchSigma
            // Con el giro aceptado, el desfase de la misma medida vale; sin giro, solo si encaja (o si tres
            // seguidas coinciden: ha cambiado de verdad)
            if m.headingObservable || innovation * innovation / s <= 9 || abs(innovation) <= 0.3 {
                let k = pitchSigma * pitchSigma / s
                pitch += k * innovation
                pitchSigma = max(0.02, (1 - k).squareRoot() * pitchSigma)
                pitchSuspects = []
            } else {
                pitchSuspects.append(m.pitch)
                if pitchSuspects.count > 3 { pitchSuspects.removeFirst(pitchSuspects.count - 3) }
                guard pitchSuspects.count == 3,
                      (pitchSuspects.max() ?? 0) - (pitchSuspects.min() ?? 0) <= max(0.3, 3 * m.pitchSigma) else { return false }
                pitch = pitchSuspects.reduce(0, +) / 3
                pitchSigma = max(0.03, m.pitchSigma)
                pitchSuspects = []
            }
        } else {
            pitch = m.pitch
            pitchSigma = max(0.03, m.pitchSigma)
        }
        lastAccepted = now
        return true
    }

    static func agree(_ ms: [SkylineAligner.Measurement]) -> Bool {
        let headings = ms.map(\.heading)
        let spread = (headings.max() ?? 0) - (headings.min() ?? 0)
        let tolerance = max(0.5, 3 * (ms.map(\.headingSigma).max() ?? 0))
        return spread <= tolerance
    }

    public func state(at now: Double) -> State {
        if headingSigma <= lockedSigma { return .locked }
        let recent = lastAccepted.map { now - $0 <= 4 } ?? false
        if recent, let lastFlat, now - lastFlat <= 2 { return .flat }
        if let started, now - started > 5, !recent { return .unclear }
        return .searching
    }

    /// Dónde buscar: en todo el margen (de la brújula y del desfase) hasta encajar, o cuando se pide
    /// `wide`; después, cerca de lo que se sabe.
    public func searchRanges(limit: Double, pitchLimit: Double, wide: Bool) -> (headings: ClosedRange<Double>, pitches: ClosedRange<Double>) {
        let limit = max(0.5, limit), pitchLimit = max(0.2, pitchLimit)
        guard !wide, headingSigma <= 1.5 else { return (-limit...limit, -pitchLimit...pitchLimit) }
        let h = max(-limit, min(limit, heading))
        let headingWidth = max(1.0, 4 * headingSigma)
        let p = pitchSigma.isFinite ? max(-pitchLimit, min(pitchLimit, pitch)) : 0
        let pitchWidth = pitchSigma.isFinite ? max(0.5, 4 * pitchSigma) : pitchLimit
        return (max(-limit, h - headingWidth)...min(limit, h + headingWidth),
                max(-pitchLimit, p - pitchWidth)...min(pitchLimit, p + pitchWidth))
    }
}
