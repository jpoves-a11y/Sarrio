import SwiftUI

/// Distintivo del pico: un monte con forma de montaña de verdad, en línea fina de acento, que crece con
/// su altitud (con nieve en la cima desde 3.000 m) y, debajo, un punto por cada vez que lo has subido
/// (desde 6, «×N»).
/// Sin fondos ni degradados: contorno de acento y un relleno muy suave.
struct PeakBadge: View {
    var count: Int
    var size: CGFloat = 44
    /// Altitud del pico: sin ella, un monte mediano
    var ele: Double? = nil

    /// De 1.700 m (el más bajo que se dibuja) a 4.000 m (lleno).
    private var heightFraction: Double {
        guard let ele else { return 0.7 }
        return min(1, max(0.42, ele / 4_000))
    }

    var body: some View {
        VStack(spacing: size * 0.07) {
            MountainGlyph(heightFraction: heightFraction, snow: (ele ?? 0) >= 3_000)
                .frame(width: size * 0.8, height: size * 0.6)
            ascents
                .frame(height: size * 0.16)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var ascents: some View {
        if count > 5 {
            Text("×\(count)")
                .font(.sarrio(size * 0.22, .semibold).monospacedDigit())
                .foregroundStyle(Theme.Colors.accent)
                .minimumScaleFactor(0.7)
        } else if count > 1 {
            HStack(spacing: size * 0.05) {
                ForEach(0..<count, id: \.self) { _ in
                    Circle().fill(Theme.Colors.accent).frame(width: size * 0.085, height: size * 0.085)
                }
            }
        } else {
            Color.clear
        }
    }
}

/// Un monte de línea con forma de montaña de verdad (a juego con la silueta de los estantes): la cima
/// principal algo a la derecha, una antecima a la izquierda, un collado y roca en las crestas, de pie
/// sobre la base del recuadro y a `heightFraction` de su alto. Con `snow`, la cima nevada, con lenguas
/// que bajan por las canales.
struct MountainGlyph: View {
    var heightFraction: Double
    var snow = false
    var lineWidth: CGFloat = 1.3

    /// El contorno: x de 0 a 1 a lo ancho; y de 0 en la base a 1 en la cima.
    private static let outline: [(x: Double, y: Double)] = [
        (0.00, 0.00), (0.08, 0.14), (0.13, 0.22), (0.17, 0.34), (0.21, 0.42), (0.25, 0.55), (0.28, 0.51),
        (0.31, 0.58), (0.35, 0.50), (0.39, 0.53), (0.44, 0.66), (0.48, 0.74), (0.52, 0.84), (0.55, 0.93),
        (0.58, 1.00), (0.61, 0.92), (0.64, 0.89), (0.68, 0.78), (0.72, 0.70), (0.76, 0.62), (0.80, 0.50),
        (0.86, 0.36), (0.92, 0.20), (1.00, 0.00),
    ]
    /// Lo que bajan las lenguas de nieve bajo su línea (en la misma escala), de derecha a izquierda.
    private static let tongues: [Double] = [0.12, 0.02, 0.09, 0.0, 0.07]
    private static let snowLine = 0.72

    var body: some View {
        Canvas { context, size in
            let lw = lineWidth
            let height = (size.height - lw) * min(1, max(0.1, heightFraction))
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: lw / 2 + x * (size.width - lw), y: size.height - lw / 2 - y * height)
            }
            var outline = Path()
            for (index, p) in Self.outline.enumerated() {
                if index == 0 { outline.move(to: point(p.x, p.y)) } else { outline.addLine(to: point(p.x, p.y)) }
            }
            var fill = outline
            fill.closeSubpath()
            context.fill(fill, with: .color(Theme.Colors.accent.opacity(0.14)))

            if snow {
                // La nieve: lo que queda por encima de la línea de nieve alrededor de la cima
                let points = Self.outline
                guard let top = points.indices.max(by: { points[$0].y < points[$1].y }) else { return }
                var a = top, b = top
                while a > 0, points[a - 1].y > Self.snowLine { a -= 1 }
                while b < points.count - 1, points[b + 1].y > Self.snowLine { b += 1 }
                func cross(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double)) -> (x: Double, y: Double) {
                    let t = (Self.snowLine - p.y) / (q.y - p.y)
                    return (p.x + (q.x - p.x) * t, Self.snowLine)
                }
                let left = cross(points[a - 1], points[a]), right = cross(points[b], points[b + 1])
                var cap = Path()
                cap.move(to: point(left.x, left.y))
                for i in a...b { cap.addLine(to: point(points[i].x, points[i].y)) }
                cap.addLine(to: point(right.x, right.y))
                for (k, tongue) in Self.tongues.enumerated() {
                    let u = Double(k + 1) / Double(Self.tongues.count + 1)
                    cap.addLine(to: point(right.x + (left.x - right.x) * u, Self.snowLine - tongue))
                }
                cap.closeSubpath()
                context.fill(cap, with: .color(.white))
                context.stroke(cap, with: .color(Theme.Colors.accent), style: StrokeStyle(lineWidth: lw * 0.6, lineJoin: .miter))
            }
            context.stroke(outline, with: .color(Theme.Colors.accent), style: StrokeStyle(lineWidth: lw, lineCap: .butt, lineJoin: .miter))
        }
    }
}
