import Foundation

/// Los topes de la calibración (automática y a mano): la brújula del iPhone se desvía unos grados, y
/// eso pondría los nombres en el pico de al lado; no se corrige más de lo que se puede desviar.
public enum SkylineMatcher {
    /// Hasta dónde se deja corregir el giro, a mano o solo: la desviación natural de la brújula del
    /// iPhone en ese momento (su `headingAccuracy`, en grados), entre 5° y 20°; 15° si iOS no la da.
    public static func headingTolerance(compassAccuracy: Double?) -> Double {
        guard let accuracy = compassAccuracy, accuracy.isFinite, accuracy > 0 else { return 15 }
        return min(20, max(5, accuracy))
    }

    /// Y el desfase vertical, unos pocos grados: la gravedad apenas se desvía.
    public static let pitchTolerance: Double = 3
}

/// Reparte los nombres de los picos por la pantalla sin que se pisen: cada uno encima de su cima y,
/// si choca con otro más importante, unos escalones más arriba (con su línea hasta la cima). Los
/// que no caben se quedan sin nombre.
///
/// Uno por zona: de más a menos importante, un pico cuya cima cae cerca (`separation` en horizontal y
/// `separationHeight` en vertical) de la de otro ya puesto no lleva nombre. Al hacer zoom las cimas se
/// separan en la pantalla y van saliendo los pequeños y los subpicos.
public enum LabelLayout {
    public struct Candidate: Sendable {
        public var id: Int64
        /// La cima en la pantalla.
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var priority: Double
        /// El escalón en el que estaba (se prueba primero: así no salta de un fotograma a otro).
        public var preferredStep: Int

        public init(id: Int64, x: Double, y: Double, width: Double, height: Double, priority: Double, preferredStep: Int = 0) {
            self.id = id
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.priority = priority
            self.preferredStep = preferredStep
        }
    }

    public struct Placement: Sendable, Equatable {
        public var id: Int64
        /// Centro de la etiqueta.
        public var x: Double
        public var y: Double
        /// La cima a la que apunta.
        public var anchorX: Double
        public var anchorY: Double
        /// Cuántos escalones ha subido para no pisar a otra.
        public var step: Int
    }

    public static func place(_ candidates: [Candidate], width: Double, height: Double, gap: Double = 6, lift: Double = 22,
                             maxSteps: Int = 4, limit: Int = 14, top: Double = 0, separation: Double = 0,
                             separationHeight: Double = 0) -> [Placement] {
        var placed: [(placement: Placement, minX: Double, minY: Double, maxX: Double, maxY: Double)] = []
        for c in candidates.sorted(by: { $0.priority > $1.priority }) {
            guard placed.count < limit else { break }
            guard c.x >= 0, c.x <= width, c.y >= top, c.y <= height else { continue }
            // Uno por zona: si su cima cae junto a la de otro más importante, sin nombre
            if separation > 0, placed.contains(where: {
                abs($0.placement.anchorX - c.x) < separation && abs($0.placement.anchorY - c.y) < separationHeight
            }) { continue }
            let x = min(width - c.width / 2 - 4, max(c.width / 2 + 4, c.x))
            let preferred = min(maxSteps, max(0, c.preferredStep))
            for step in [preferred] + (0...maxSteps).filter({ $0 != preferred }) {
                let bottom = c.y - lift - Double(step) * (c.height + gap)
                let rect = (minX: x - c.width / 2, minY: bottom - c.height, maxX: x + c.width / 2, maxY: bottom)
                guard rect.minY >= top else { continue }
                let clash = placed.contains {
                    rect.minX < $0.maxX + gap && rect.maxX > $0.minX - gap && rect.minY < $0.maxY + gap && rect.maxY > $0.minY - gap
                }
                if !clash {
                    placed.append((Placement(id: c.id, x: x, y: bottom - c.height / 2, anchorX: c.x, anchorY: c.y, step: step),
                                   rect.minX, rect.minY, rect.maxX, rect.maxY))
                    break
                }
            }
        }
        return placed.map { $0.placement }
    }
}
