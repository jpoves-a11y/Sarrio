import Combine
import SarrioKit
import SwiftUI
import UIKit

/// La portada del perfil: tu cima más alta en relieve 3D (las vistas que la app pinta para el widget
/// del vuelo), con un acercamiento muy lento, y su nombre. Se estira al tirar hacia abajo y, al
/// tocarla, vuelas a esa cima en el Globo. Mientras no hay vistas, una cordillera dibujada.
struct ProfileCover: View {
    static let height: CGFloat = 250
    /// El espacio de coordenadas del desplazamiento del perfil.
    nonisolated static let space = "profile"

    var peak: PeakRef?
    var onOpen: (Int64) -> Void

    @State private var image: UIImage?
    @State private var drift = false

    var body: some View {
        GeometryReader { geo in
            let pull = max(0, geo.frame(in: .named(Self.space)).minY)
            ZStack(alignment: .bottomTrailing) {
                backdrop(width: geo.size.width, height: geo.size.height + pull)
                // Para leer la hora y el engranaje arriba, y el nombre abajo
                LinearGradient(colors: [.black.opacity(0.34), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))
                LinearGradient(colors: [.clear, .black.opacity(0.42)], startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom)
                if let peak { label(peak) }
            }
            .frame(width: geo.size.width, height: geo.size.height + pull)
            .clipped()
            .offset(y: -pull)
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let id = peak?.id else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            onOpen(id)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(peak.map { "Tu techo: \($0.displayName)" } ?? "Portada")
        .accessibilityAddTraits(peak == nil ? [] : .isButton)
        .task(id: peak?.id) { load() }
        .onReceive(NotificationCenter.default.publisher(for: .sarrioPeakViewsRendered)) { _ in load() }
    }

    @ViewBuilder private func backdrop(width: CGFloat, height: CGFloat) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                // Un acercamiento muy lento, como el principio de un vuelo
                .scaleEffect(drift ? 1.09 : 1, anchor: UnitPoint(x: 0.5, y: 0.34))
                .animation(.easeInOut(duration: 26).repeatForever(autoreverses: true), value: drift)
                .onAppear { drift = true }
                .transition(.opacity)
        } else {
            // Un cielo de anochecer con una cordillera clara (la hora, el engranaje y el nombre, en blanco)
            ZStack(alignment: .bottom) {
                Color(red: 0.17, green: 0.21, blue: 0.27)
                ShelfSilhouetteView(drawing: ShelfSilhouette.standard(id: "perfil-\(peak?.id ?? 0)", highest: peak?.ele), height: 120)
                    .padding(.horizontal, -8)
            }
            .frame(width: width, height: height)
        }
    }

    private func label(_ peak: PeakRef) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text("TU TECHO")
                .font(.sarrio(11, .semibold))
                .tracking(1.4)
                .opacity(0.85)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(peak.displayName).font(.sarrio(19, .semibold))
                if let ele = peak.ele {
                    Text("\(ele.groupedInteger) m").font(.sarrio(14, .medium).monospacedDigit()).opacity(0.9)
                }
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .multilineTextAlignment(.trailing)
        .padding(.trailing, Theme.Spacing.m)
        .padding(.bottom, 14)
    }

    private func load() {
        guard let id = peak?.id else {
            image = nil
            return
        }
        let found = WidgetPublisher.view(ofPeak: id)
        withAnimation(.easeInOut(duration: 0.6)) { image = found }
    }
}
