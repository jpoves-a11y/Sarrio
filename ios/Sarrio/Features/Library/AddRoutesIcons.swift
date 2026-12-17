import SwiftUI

/// Importar rutas para hacer: la ruta a puntos en S de la salida a la X (como `RouteDesignIcon`),
/// con la flecha de importar en medio y un hueco en los puntos a su alrededor. Caja de 100 × 100.
struct ImportPlannedIcon: View {
    var body: some View {
        Canvas { context, size in
            let u = min(size.width, size.height) / 100
            context.translateBy(x: (size.width - 100 * u) / 2, y: (size.height - 100 * u) / 2)
            context.scaleBy(x: u, y: u)
            var glyph = Path()
            glyph.move(to: CGPoint(x: 51, y: 22)); glyph.addLine(to: CGPoint(x: 51, y: 60))
            glyph.move(to: CGPoint(x: 38, y: 48)); glyph.addLine(to: CGPoint(x: 51, y: 61)); glyph.addLine(to: CGPoint(x: 64, y: 48))
            glyph.move(to: CGPoint(x: 30, y: 57)); glyph.addLine(to: CGPoint(x: 30, y: 72))
            glyph.addLine(to: CGPoint(x: 72, y: 72)); glyph.addLine(to: CGPoint(x: 72, y: 57))

            context.drawLayer { layer in
                RouteIconParts.dottedRoute(in: &layer)
                layer.blendMode = .destinationOut
                layer.stroke(glyph, with: .color(.black), style: StrokeStyle(lineWidth: 20, lineCap: .round, lineJoin: .round))
                layer.fill(Path(CGRect(x: 30, y: 57, width: 42, height: 15)), with: .color(.black))
            }
            context.stroke(glyph, with: .foreground, style: StrokeStyle(lineWidth: 6.4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Importar rutas ya hechas: dos banderas de meta a cuadros, cruzadas. Caja de 100 × 100.
struct FinishFlagsIcon: View {
    var body: some View {
        Canvas { context, size in
            let u = min(size.width, size.height) / 100
            context.translateBy(x: (size.width - 100 * u) / 2, y: (size.height - 100 * u) / 2)
            context.scaleBy(x: u, y: u)
            // La de la izquierda, reflejada (la tela hacia fuera); los mástiles se cruzan abajo
            Self.flag(in: context, at: CGPoint(x: 40, y: 8), angle: -17, mirrored: true)
            Self.flag(in: context, at: CGPoint(x: 60, y: 8), angle: 17, mirrored: false)
        }
        .accessibilityHidden(true)
    }

    /// Una bandera: el mástil baja desde `top` y la tela ondea hacia un lado, a cuadros.
    private static func flag(in context: GraphicsContext, at top: CGPoint, angle: Double, mirrored: Bool) {
        var ctx = context
        ctx.translateBy(x: top.x, y: top.y)
        ctx.rotate(by: .degrees(angle))
        if mirrored { ctx.scaleBy(x: -1, y: 1) }
        var cloth = Path()
        cloth.move(to: CGPoint(x: 0, y: 3))
        cloth.addCurve(to: CGPoint(x: 36, y: 3), control1: CGPoint(x: 11, y: -1), control2: CGPoint(x: 23, y: 7))
        cloth.addLine(to: CGPoint(x: 36, y: 29))
        cloth.addCurve(to: CGPoint(x: 0, y: 29), control1: CGPoint(x: 23, y: 33), control2: CGPoint(x: 11, y: 25))
        cloth.closeSubpath()
        // Los cuadros, recortados a la tela
        var squares = ctx
        squares.clip(to: cloth)
        for row in 0 ..< 4 {
            for column in 0 ..< 4 where (row + column) % 2 == 0 {
                squares.fill(Path(CGRect(x: Double(column) * 9, y: -4 + Double(row) * 9.5, width: 9, height: 9.5)), with: .foreground)
            }
        }
        ctx.stroke(cloth, with: .foreground, style: StrokeStyle(lineWidth: 4.6, lineJoin: .round))
        var pole = Path()
        pole.move(to: .zero)
        pole.addLine(to: CGPoint(x: 0, y: 86))
        ctx.stroke(pole, with: .foreground, style: StrokeStyle(lineWidth: 6.2, lineCap: .round))
    }
}

/// Lo que comparten los iconos de rutas: la salida, la S a puntos y la X del final (caja de 100 × 100).
enum RouteIconParts {
    static func dottedRoute(in layer: inout GraphicsContext) {
        var route = Path()
        route.move(to: CGPoint(x: 13, y: 87))
        route.addCurve(to: CGPoint(x: 83, y: 71), control1: CGPoint(x: 40, y: 97), control2: CGPoint(x: 85, y: 93))
        route.addCurve(to: CGPoint(x: 19, y: 32), control1: CGPoint(x: 81, y: 51), control2: CGPoint(x: 19, y: 55))
        route.addCurve(to: CGPoint(x: 68, y: 11), control1: CGPoint(x: 19, y: 11), control2: CGPoint(x: 54, y: 8))
        layer.stroke(route, with: .foreground, style: StrokeStyle(lineWidth: 6.6, lineCap: .round, dash: [1.5, 9.5]))
        layer.fill(Path(ellipseIn: CGRect(x: 7.6, y: 81.6, width: 10.8, height: 10.8)), with: .foreground)
        var cross = Path()
        cross.move(to: CGPoint(x: 75, y: 4)); cross.addLine(to: CGPoint(x: 90, y: 19))
        cross.move(to: CGPoint(x: 90, y: 4)); cross.addLine(to: CGPoint(x: 75, y: 19))
        layer.stroke(cross, with: .foreground, style: StrokeStyle(lineWidth: 6.6, lineCap: .round))
    }
}
