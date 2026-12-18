import SwiftUI

/// Las alturas de la hoja del diseñador.
enum DesignerSheetHeight: Equatable {
    case collapsed, medium, large

    /// Puntos de alto para una pantalla de `screen` puntos (con la zona segura de abajo).
    func points(in screen: CGFloat) -> CGFloat {
        switch self {
        case .collapsed: 196
        case .medium: screen * 0.5
        case .large: screen * 0.88
        }
    }
}

/// La hoja del diseñador: a todo el ancho y pegada abajo (la del sistema, a media altura, flota
/// separada de los lados en iOS 26). Se arrastra por el asa entre tres alturas con un muelle; el mapa
/// sigue respondiendo por encima.
struct DesignerSheet<Content: View>: View {
    @Binding var height: DesignerSheetHeight
    /// Alto de la pantalla entera.
    var screen: CGFloat
    @ViewBuilder var content: () -> Content

    @State private var drag: CGFloat = 0

    var body: some View {
        let base = height.points(in: screen)
        let current = min(screen * 0.92, max(120, base - drag))
        VStack(spacing: 0) {
            grabber
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .frame(height: current, alignment: .top)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.hero, topTrailingRadius: Theme.Radius.hero, style: .continuous)
                .fill(Theme.Colors.page)
                .ignoresSafeArea(edges: .bottom)
        )
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.hero, topTrailingRadius: Theme.Radius.hero, style: .continuous))
        .elevation(.high)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(edges: .bottom)
        .sensoryFeedback(.selection, trigger: height)
    }

    /// El asa: se arrastra para cambiar de altura; un toque pasa a la siguiente.
    private var grabber: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(Theme.Colors.textSecondary.opacity(0.35))
            .frame(width: 38, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag = $0.translation.height }
                    .onEnded { value in
                        let projected = height.points(in: screen) - value.predictedEndTranslation.height
                        let target = [DesignerSheetHeight.collapsed, .medium, .large].min {
                            abs($0.points(in: screen) - projected) < abs($1.points(in: screen) - projected)
                        } ?? height
                        withAnimation(Theme.Motion.spring) {
                            height = target
                            drag = 0
                        }
                    }
            )
            .onTapGesture {
                withAnimation(Theme.Motion.spring) {
                    height = switch height {
                    case .collapsed: .medium
                    case .medium: .large
                    case .large: .collapsed
                    }
                }
            }
            .accessibilityLabel("Altura de la hoja")
            .accessibilityAddTraits(.isButton)
    }
}
