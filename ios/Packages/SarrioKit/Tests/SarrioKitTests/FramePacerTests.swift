import Foundation
import Testing
@testable import SarrioKit

/// Un temblor fijo de ±`amplitude` segundos (pseudoaleatorio y repetible).
private struct Jitter {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    let amplitude: Double

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let unit = Double(state >> 11) / Double(1 << 53)
        return (unit * 2 - 1) * amplitude
    }
}

/// Pasa una serie de horas por el ritmo y devuelve lo escrito (fotograma y hueco), con el pendiente.
private func pace(_ times: [Double], start: Double, end: Double? = nil, fps: Double = 30) -> (out: [(frame: Int, slot: Int)], pacer: FramePacer<Int>) {
    var pacer = FramePacer<Int>(fps: fps)
    pacer.begin(at: start)
    if let end { pacer.finish(at: end) }
    var out: [(frame: Int, slot: Int)] = []
    for (index, time) in times.enumerated() {
        if let written = pacer.add(index, at: time) { out.append(written) }
    }
    if let last = pacer.flush() { out.append(last) }
    return (out, pacer)
}

@Suite struct FramePacerTests {
    @Test func takesEveryOtherFrameOfA60HzScreen() {
        let start = 1_000.0
        let times = (0..<600).map { start + Double($0) / 60 }
        let (out, pacer) = pace(times, start: start)
        let slots = out.map(\.slot)
        #expect(abs(out.count - 300) <= 1)
        #expect(slots == Array(slots.indices))
        // El del centro de cada hueco: los pares (el último puede ser el impar que quedaba)
        #expect(out.dropLast().allSatisfy { $0.frame % 2 == 0 })
        #expect(pacer.firstSlot == 0)
        #expect(pacer.endSlot == slots.count)
        #expect(pacer.heldSlots == 0)
        #expect(pacer.written + pacer.discarded == times.count)
    }

    @Test func jitterNeitherDoublesNorSkips() {
        var jitter = Jitter(amplitude: 0.003)
        let start = 50.0
        // Con un desfase de un cuarto de hueco: dos fotogramas a la misma distancia del centro
        let times = (0..<900).map { start + 0.0042 + Double($0) / 60 + jitter.next() }
        let (out, pacer) = pace(times, start: start)
        let slots = out.map(\.slot)
        #expect(zip(slots, slots.dropFirst()).allSatisfy { $1 == $0 + 1 })
        #expect(abs(out.count - 450) <= 1)
        // Cada uno cerca del centro de su hueco
        for written in out {
            let center = start + Double(written.slot) / 30
            #expect(abs(times[written.frame] - center) <= 0.0125)
        }
        #expect(pacer.heldSlots == 0)
    }

    @Test func dropsWhatIsOutsideTheWindow() {
        var pacer = FramePacer<Int>(fps: 30)
        // Antes de empezar, nada
        #expect(pacer.add(0, at: 9.9) == nil)
        pacer.begin(at: 10)
        // Antes del principio (más de medio hueco), fuera
        #expect(pacer.add(1, at: 9.95) == nil)
        var out: [Int] = []
        for k in 0...60 {
            if let written = pacer.add(2 + k, at: 10 + Double(k) / 60) { out.append(written.slot) }
        }
        pacer.finish(at: 11)
        // Después del final, fuera
        for k in 0..<30 {
            if let written = pacer.add(200 + k, at: 11.1 + Double(k) / 60) { out.append(written.slot) }
        }
        if let last = pacer.flush() { out.append(last.slot) }
        #expect(out.first == 0)
        #expect((out.last ?? 0) <= 30)
        #expect(pacer.discarded >= 32)
    }

    @Test func aHitchHoldsTheLastFrameWithoutABurst() {
        let start = 0.0
        let before = (0..<60).map { start + Double($0) / 60 }
        let after = (0..<60).map { start + 1.2 + Double($0) / 60 }
        let (out, pacer) = pace(before + after, start: start)
        let slots = out.map(\.slot)
        let steps = zip(slots, slots.dropFirst()).map { $1 - $0 }
        // Un salto de unos 6 huecos (200 ms) y el resto seguidos: nunca dos en el mismo hueco
        #expect(steps.filter { $0 > 1 }.count == 1)
        #expect((steps.max() ?? 0) >= 6 && (steps.max() ?? 0) <= 8)
        #expect(steps.allSatisfy { $0 >= 1 })
        #expect(pacer.heldSlots >= 5)
    }

    @Test func keepsEveryFrameOfA30HzStream() {
        var jitter = Jitter(amplitude: 0.004)
        let times = (0..<300).map { 7 + Double($0) / 30 + jitter.next() }
        let (out, pacer) = pace(times, start: 7)
        #expect(out.count == 300)
        #expect(out.map(\.frame) == Array(0..<300))
        #expect(out.map(\.slot) == Array(0..<300))
        #expect(pacer.discarded == 0)
    }

    @Test func doesNotDriftWithA120HzScreen() {
        let times = (0..<1_200).map { 3 + Double($0) / 120 }
        let (out, pacer) = pace(times, start: 3)
        let slots = out.map(\.slot)
        #expect(abs(out.count - 300) <= 1)
        #expect(zip(slots, slots.dropFirst()).allSatisfy { $1 == $0 + 1 })
        // 10 s de pantalla son 10 s de vídeo
        #expect(abs((pacer.endSlot ?? 0) - 300) <= 1)
    }

    @Test func startsWhereTheFirstFrameLands() {
        // El primer fotograma llega 40 ms tarde: el vídeo empieza en su hueco, no en negro
        let times = (0..<60).map { 20.04 + Double($0) / 60 }
        let (out, pacer) = pace(times, start: 20)
        #expect(pacer.firstSlot == 1)
        #expect(out.first?.slot == 1)
    }
}
