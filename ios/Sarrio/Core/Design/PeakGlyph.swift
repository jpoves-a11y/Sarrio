import SwiftUI

/// Distintivo del pico: un monte de línea fina en el color de acento que crece con su altitud (con
/// nieve en la cima desde 3.000 m) y, debajo, un punto por cada vez que lo has subido (desde 6, «×N»).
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

/// Un monte de línea: la cima principal y un hombro a su izquierda, de pie sobre la base del
/// recuadro, a `heightFraction` de su alto. Con `snow`, la cima nevada (blanca, con un borde dentado).
struct MountainGlyph: View {
    var heightFraction: Double
    var snow = false
    var lineWidth: CGFloat = 1.3

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let base = h - lineWidth / 2
            let top = base - (h - lineWidth) * min(1, max(0.1, heightFraction))
            let peakH = base - top
            let apex = CGPoint(x: w * 0.6, y: top)
            let shoulder = CGPoint(x: w * 0.3, y: base - peakH * 0.56)
            let col = CGPoint(x: w * 0.41, y: base - peakH * 0.42)

            var outline = Path()
            outline.move(to: CGPoint(x: lineWidth / 2, y: base))
            outline.addLine(to: shoulder)
            outline.addLine(to: col)
            outline.addLine(to: apex)
            outline.addLine(to: CGPoint(x: w - lineWidth / 2, y: base))
            var fill = outline
            fill.closeSubpath()
            context.fill(fill, with: .color(Theme.Colors.accent.opacity(0.14)))

            if snow {
                // La nieve: el tercio de arriba de la cima, con el borde de abajo dentado
                let depth = peakH * 0.3
                // Cuánto se mueve cada ladera en x por cada punto que se baja (la izquierda, hacia el collado)
                let leftSlope = (col.x - apex.x) / max(1, col.y - apex.y)
                let rightSlope = (w - lineWidth / 2 - apex.x) / max(1, base - apex.y)
                let y = apex.y + depth
                let left = CGPoint(x: apex.x + depth * leftSlope, y: y)
                let right = CGPoint(x: apex.x + depth * rightSlope, y: y)
                var cap = Path()
                cap.move(to: apex)
                cap.addLine(to: right)
                let teeth = 3
                for i in 1...teeth {
                    let t = CGFloat(i) / CGFloat(teeth)
                    let x = right.x + (left.x - right.x) * t
                    let mid = right.x + (left.x - right.x) * (t - 0.5 / CGFloat(teeth))
                    cap.addLine(to: CGPoint(x: mid, y: y - depth * 0.28))
                    cap.addLine(to: CGPoint(x: x, y: y))
                }
                cap.closeSubpath()
                context.fill(cap, with: .color(.white))
                context.stroke(cap, with: .color(Theme.Colors.accent), style: StrokeStyle(lineWidth: lineWidth * 0.7, lineJoin: .miter))
            }
            context.stroke(outline, with: .color(Theme.Colors.accent), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .miter))
        }
    }
}
