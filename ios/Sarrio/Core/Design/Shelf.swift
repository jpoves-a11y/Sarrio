import SarrioKit
import SwiftUI

/// Qué estantes están desplegados (por su id), guardado en el iPhone: al volver, como los dejaste.
@MainActor
@Observable
final class ShelfMemory {
    static let shared = ShelfMemory()
    private static let key = "shelves.expanded"
    private var expanded: [String: Bool]

    private init() {
        expanded = (UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Bool]) ?? [:]
    }

    func isExpanded(_ id: String, default fallback: Bool) -> Bool {
        expanded[id] ?? fallback
    }

    func set(_ id: String, expanded value: Bool) {
        expanded[id] = value
        UserDefaults.standard.set(expanded, forKey: Self.key)
    }
}

/// Estante: un bloque bien delimitado (fondo gris suave, esquinas pequeñas y un filo fino) con su
/// cabecera —título en versalitas, resumen y un chevron— que se pliega y se despliega con un muelle
/// y háptica. Bajo la cabecera va su resumen gráfico (`peek`: una silueta, miniaturas, una barra),
/// que se ve también plegado. Se acuerda de cómo lo dejaste (`ShelfMemory`).
struct Shelf<Peek: View, Content: View>: View {
    /// Estable entre sesiones: con él se recuerda si estaba plegado
    let id: String
    let title: String
    var summary: String? = nil
    /// Si nunca se ha tocado
    var defaultExpanded = true
    /// El resumen gráfico también desplegado (la silueta) o solo plegado (las miniaturas de emblemas)
    var peekWhenExpanded = true
    @ViewBuilder var peek: () -> Peek
    @ViewBuilder var content: () -> Content

    private var memory: ShelfMemory { .shared }
    private var expanded: Bool { memory.isExpanded(id, default: defaultExpanded) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(Theme.Motion.spring) { memory.set(id, expanded: !expanded) }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(expanded ? "Desplegado" : "Plegado")
            .accessibilityHint(expanded ? "Toca para plegarlo" : "Toca para desplegarlo")
            if peekWhenExpanded || !expanded { peek() }
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle().fill(Theme.Colors.separator).frame(height: 0.5)
                        .padding(.top, 12)
                    content()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.groupedBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .sensoryFeedback(.selection, trigger: expanded)
    }

    /// El título y el chevron en una línea, y el resumen debajo (los nombres largos no se cortan).
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(title.uppercased())
                    .font(.sarrio(12, .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Spacing.s)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .rotationEffect(.degrees(expanded ? 0 : -90))
            }
            if let summary {
                Text(summary)
                    .font(.sarrio(13).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
    }
}

extension Shelf where Peek == EmptyView {
    init(id: String, title: String, summary: String? = nil, defaultExpanded: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.init(id: id, title: title, summary: summary, defaultExpanded: defaultExpanded, peek: { EmptyView() }, content: content)
    }
}

/// Bloque: el mismo aspecto que un estante (fondo gris suave, esquinas pequeñas y un filo fino), sin
/// plegarse. Su título en versalitas, un resumen debajo y una acción a la derecha («Ver todas»).
struct Block<Action: View, Content: View>: View {
    var title: String
    var summary: String? = nil
    @ViewBuilder var action: () -> Action
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(title.uppercased())
                    .font(.sarrio(12, .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Spacing.s)
                action()
            }
            .accessibilityAddTraits(.isHeader)
            if let summary {
                Text(summary)
                    .font(.sarrio(13).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.groupedBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
    }
}

/// La silueta de un estante de picos (`SarrioKit.ShelfSilhouette`): la sierra en línea fina de acento
/// con un relleno suave, la de detrás más clara, la nieve de las cimas altas y tus cimas marcadas.
struct ShelfSilhouetteView: View {
    var drawing: ShelfSilhouette.Drawing
    var height: CGFloat = 46
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let drawing = self.drawing
        let snowColor = scheme == .dark ? Color(white: 0.92) : .white
        Canvas { context, size in
            func point(_ p: ShelfSilhouette.Point) -> CGPoint {
                CGPoint(x: p.x * size.width, y: size.height - p.y * (size.height - 1.5))
            }
            func line(_ points: [ShelfSilhouette.Point]) -> Path {
                var path = Path()
                for (index, p) in points.enumerated() {
                    if index == 0 { path.move(to: point(p)) } else { path.addLine(to: point(p)) }
                }
                return path
            }
            func area(_ points: [ShelfSilhouette.Point]) -> Path {
                var path = line(points)
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: size.height))
                path.closeSubpath()
                return path
            }
            let shelf = Theme.Colors.groupedBackground
            let accent = Theme.Colors.accent
            let stroke = StrokeStyle(lineWidth: 1.2, lineCap: .butt, lineJoin: .miter, miterLimit: 6)
            // Detrás, más clara (tapada luego por la de delante)
            if drawing.back.count > 1 {
                let back = area(drawing.back)
                context.fill(back, with: .color(shelf))
                context.fill(back, with: .color(accent.opacity(0.06)))
                context.stroke(line(drawing.back), with: .color(accent.opacity(0.3)), lineWidth: 0.8)
            }
            guard drawing.line.count > 1 else { return }
            let front = area(drawing.line)
            context.fill(front, with: .color(shelf))
            context.fill(front, with: .color(accent.opacity(0.13)))
            for cap in drawing.snow where cap.count > 2 {
                var path = line(cap)
                path.closeSubpath()
                context.fill(path, with: .color(snowColor))
                context.stroke(path, with: .color(accent.opacity(0.5)), lineWidth: 0.6)
            }
            context.stroke(line(drawing.line), with: .color(accent), style: stroke)
            // Tus cimas, sobre la línea (la más alta, un poco mayor)
            let top = drawing.dots.map(\.y).max()
            for dot in drawing.dots {
                let c = point(dot), r: CGFloat = dot.y == top ? 2.8 : 2.1
                context.fill(Path(ellipseIn: CGRect(x: c.x - r - 1.1, y: c.y - r - 1.1, width: (r + 1.1) * 2, height: (r + 1.1) * 2)), with: .color(shelf))
                context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(accent))
            }
        }
        .frame(height: height)
        .padding(.top, 10)
        .accessibilityHidden(true)
    }
}
