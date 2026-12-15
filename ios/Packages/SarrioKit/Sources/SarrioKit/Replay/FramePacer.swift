import Foundation

/// Elige los fotogramas de una grabación en directo para un vídeo a ritmo fijo.
///
/// ReplayKit da los fotogramas de la pantalla a su ritmo (unos 60 por segundo, alguno menos si el
/// iPhone va cargado), cada uno con su hora; el vídeo va a `fps` fijos. Cada hueco del vídeo (1/fps s
/// desde `begin`) se queda con el fotograma más cercano a su centro. Para saberlo hay que ver el
/// siguiente, así que se guarda uno pendiente hasta que llega otro de un hueco posterior.
///
/// Tras un parón no hay ráfagas: los huecos vacíos mantienen el fotograma anterior, como pasó. Y no
/// deriva: el hueco sale de la hora del fotograma, no de cuántos van.
public struct FramePacer<Frame> {
    public let fps: Double
    /// Hora del principio del vídeo (hueco 0), o nil antes de empezar.
    public private(set) var start: Double?
    /// Hora del final: lo que llegue después no entra.
    public private(set) var end: Double?
    /// El primer hueco escrito: el vídeo empieza en él.
    public private(set) var firstSlot: Int?
    /// El último hueco escrito.
    public private(set) var lastSlot: Int?
    /// Fotogramas escritos y descartados.
    public private(set) var written = 0
    public private(set) var discarded = 0
    private var pending: (frame: Frame, time: Double, slot: Int)?

    public init(fps: Double = 30) {
        self.fps = max(1, fps)
    }

    public mutating func begin(at time: Double) {
        start = time
    }

    public mutating func finish(at time: Double) {
        end = time
    }

    /// Añade el fotograma de la hora `time` (en segundos). Devuelve el que ya se puede escribir, con su
    /// hueco, o nil.
    public mutating func add(_ frame: Frame, at time: Double) -> (frame: Frame, slot: Int)? {
        let half = 0.5 / fps
        guard let start, time >= start - half else {
            discarded += 1
            return nil
        }
        if let end, time > end + half {
            discarded += 1
            return nil
        }
        let slot = max(0, Int(((time - start) * fps).rounded()))
        // Su hueco ya está escrito (o llega desordenado)
        if let lastSlot, slot <= lastSlot {
            discarded += 1
            return nil
        }
        guard let held = pending else {
            pending = (frame, time, slot)
            return nil
        }
        if slot < held.slot {
            discarded += 1
            return nil
        }
        if slot == held.slot {
            // Se queda el más cercano al centro del hueco
            let center = start + Double(slot) / fps
            if abs(time - center) < abs(held.time - center) {
                pending = (frame, time, slot)
            }
            discarded += 1
            return nil
        }
        pending = (frame, time, slot)
        return emit(held.frame, slot: held.slot)
    }

    /// Al terminar: el fotograma que quedaba pendiente.
    public mutating func flush() -> (frame: Frame, slot: Int)? {
        guard let held = pending else { return nil }
        pending = nil
        return emit(held.frame, slot: held.slot)
    }

    /// Dónde acaba el vídeo, en huecos: justo después del último escrito.
    public var endSlot: Int? { lastSlot.map { $0 + 1 } }

    /// Huecos del vídeo sin fotograma propio (se ve el anterior): los parones.
    public var heldSlots: Int {
        guard let firstSlot, let lastSlot else { return 0 }
        return lastSlot - firstSlot + 1 - written
    }

    private mutating func emit(_ frame: Frame, slot: Int) -> (frame: Frame, slot: Int) {
        if firstSlot == nil { firstSlot = slot }
        lastSlot = slot
        written += 1
        return (frame, slot)
    }
}

extension FramePacer: Sendable where Frame: Sendable {}
