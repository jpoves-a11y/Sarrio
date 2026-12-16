import SwiftUI

/// El icono del diseñador de rutas: una ruta a puntos en S desde la salida hasta la X, con un lápiz
/// algo inclinado encima (los puntos dejan un hueco a su alrededor para que se lea limpio). En línea
/// fina, como la lupa de «Picos a la vista»: se dibuja en una caja de 100 × 100 y se escala al marco.
struct RouteDesignIcon: View {
    var body: some View {
        Canvas { context, size in
            let u = min(size.width, size.height) / 100
            // Centrado si el marco no es cuadrado
            context.translateBy(x: (size.width - 100 * u) / 2, y: (size.height - 100 * u) / 2)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * u, y: y * u) }

            // El lápiz: la punta abajo a la izquierda y el cuerpo hacia arriba, inclinado 65°
            let angle = -65 * CGFloat.pi / 180
            let tip = CGPoint(x: 38.3, y: 77.2)
            /// De las medidas del lápiz (a lo largo desde la punta, a lo ancho) a la caja.
            func q(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                p(tip.x + along * cos(angle) - across * sin(angle), tip.y + along * sin(angle) + across * cos(angle))
            }
            var outline = Path()
            outline.move(to: q(0, 0))
            outline.addLine(to: q(18, -10))
            outline.addLine(to: q(60, -10))
            outline.addLine(to: q(60, 10))
            outline.addLine(to: q(18, 10))
            outline.closeSubpath()

            // La ruta: la salida, la S a puntos y la X; con un hueco alrededor del lápiz
            context.drawLayer { layer in
                var route = Path()
                route.move(to: p(13, 87))
                route.addCurve(to: p(83, 71), control1: p(40, 97), control2: p(85, 93))
                route.addCurve(to: p(19, 32), control1: p(81, 51), control2: p(19, 55))
                route.addCurve(to: p(68, 11), control1: p(19, 11), control2: p(54, 8))
                layer.stroke(route, with: .foreground,
                             style: StrokeStyle(lineWidth: 6.6 * u, lineCap: .round, dash: [1.5 * u, 9.5 * u]))
                layer.fill(Path(ellipseIn: CGRect(x: 7.6 * u, y: 81.6 * u, width: 10.8 * u, height: 10.8 * u)), with: .foreground)
                var cross = Path()
                cross.move(to: p(75, 4))
                cross.addLine(to: p(90, 19))
                cross.move(to: p(90, 4))
                cross.addLine(to: p(75, 19))
                layer.stroke(cross, with: .foreground, style: StrokeStyle(lineWidth: 6.6 * u, lineCap: .round))
                // El hueco: se borra la silueta del lápiz con un margen
                layer.blendMode = .destinationOut
                layer.fill(outline, with: .color(.black))
                layer.stroke(outline, with: .color(.black), style: StrokeStyle(lineWidth: 15 * u, lineJoin: .round))
            }

            // El lápiz: contorno, la madera de la punta y la banda del final; la mina, rellena
            var pencil = outline
            pencil.move(to: q(18, -10))
            pencil.addLine(to: q(18, 10))
            pencil.move(to: q(48, -10))
            pencil.addLine(to: q(48, 10))
            context.stroke(pencil, with: .foreground, style: StrokeStyle(lineWidth: 6 * u, lineCap: .round, lineJoin: .round))
            var lead = Path()
            lead.move(to: q(0, 0))
            lead.addLine(to: q(6.8, -3.8))
            lead.addLine(to: q(6.8, 3.8))
            lead.closeSubpath()
            context.fill(lead, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}
