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

/// La silueta de un estante de picos: sus cimas de oeste a este, cada una a su altura, en línea
/// fina de acento con un relleno muy suave (`SarrioKit.ShelfSilhouette`).
struct ShelfSilhouetteView: View {
    var peaks: [(ele: Double?, lon: Double)]
    var height: CGFloat = 30

    var body: some View {
        let points = ShelfSilhouette.outline(peaks)
        Canvas { context, size in
            guard points.count > 1 else { return }
            var line = Path()
            for (index, point) in points.enumerated() {
                let p = CGPoint(x: point.x * size.width, y: size.height - point.y * (size.height - 1.5))
                if index == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            var fill = line
            fill.closeSubpath()
            context.fill(fill, with: .color(Theme.Colors.accent.opacity(0.12)))
            context.stroke(line, with: .color(Theme.Colors.accent), style: StrokeStyle(lineWidth: 1.2, lineCap: .butt, lineJoin: .miter))
        }
        .frame(height: height)
        .padding(.top, 10)
        .accessibilityHidden(true)
    }
}
