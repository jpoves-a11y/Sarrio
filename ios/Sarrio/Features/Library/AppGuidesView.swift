import SwiftUI

/// Cómo sacar una salida de otras apps y pasársela a Sarrio con «Compartir».
struct AppGuidesView: View {
    /// Abrir el diseñador de rutas (cierra «Añadir rutas» antes).
    var onDesign: (() -> Void)?
    /// Solo estas apps (abiertas), en vez de todas.
    var only: [String]? = nil

    private var shown: [Guide] { only.map { names in Self.guides.filter { names.contains($0.app) } } ?? Self.guides }
    private var isSingle: Bool { shown.count == 1 }
    /// Wikiloc y Komoot cobran por exportar desde el móvil
    private var showsDesktopNote: Bool { shown.contains { ["Wikiloc", "Komoot"].contains($0.app) } }

    struct Guide: Identifiable {
        var app: String
        var steps: [String]
        var note: String?
        var id: String { app }
    }

    static let guides: [Guide] = [
        Guide(app: "Garmin Connect", steps: [
            "En Safari, entra en connect.garmin.com y abre la actividad.",
            "Toca ⚙︎ › Exportar a GPX (o Exportar original, el FIT).",
            "En Descargas, compártelo con Sarrio.",
        ], note: "Desde la app del iPhone no siempre se puede exportar; la web sí deja."),
        Guide(app: "Suunto", steps: [
            "Abre la actividad y toca ⋮.",
            "Exportar FIT o Exportar GPX, y elige Sarrio.",
        ], note: nil),
        Guide(app: "COROS", steps: [
            "Abre la actividad y toca ⋯ › Exportar.",
            "Elige FIT o GPX, y luego Sarrio.",
        ], note: nil),
        Guide(app: "Wikiloc", steps: [
            "En el ordenador, entra en wikiloc.com con tu cuenta gratuita y abre la ruta.",
            "Toca Descargar y elige GPX.",
            "Pásalo al iPhone (AirDrop, correo o iCloud Drive) y ábrelo con Sarrio.",
        ], note: "Gratis solo desde el ordenador: en la app de Wikiloc del móvil, exportar la ruta es de Wikiloc Premium."),
        Guide(app: "Komoot", steps: [
            "En el ordenador, entra en komoot.com y abre la ruta.",
            "Toca ⋯ › Descargar GPX.",
            "Pásalo al iPhone (AirDrop, correo o iCloud Drive) y ábrelo con Sarrio.",
        ], note: "Gratis solo desde el ordenador: en la app de Komoot del móvil, exportar es de pago."),
        Guide(app: "Polar Flow", steps: [
            "En flow.polar.com, abre la sesión.",
            "Exportar › GPX o TCX, y compártelo con Sarrio.",
        ], note: "Lo de los últimos 30 días llega solo si conectas Polar."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isSingle ? "Desde \(shown[0].app)" : "Desde otra app")
                        .font(.sarrio(24, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    if only == nil {
                        Text("Abre la salida en tu app, toca Compartir o Exportar y elige Sarrio. Te preguntaremos si la has hecho o la quieres hacer. Si Sarrio no aparece, guárdala en Archivos y elígela desde «Elegir archivos».")
                            .font(.sarrio(15))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // Wikiloc y Komoot cobran por exportar desde el móvil
                if showsDesktopNote {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Label("Wikiloc y Komoot: gratis desde el ordenador", systemImage: "desktopcomputer")
                        .font(.sarrio(16, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text("En sus apps del móvil, exportar una ruta es de pago. Descárgala en su web desde un ordenador y pásala al iPhone.")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let onDesign {
                        Button(action: onDesign) {
                            Label("¿Sin ordenador a mano? Diséñala en Sarrio", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.sarrio(14, .semibold))
                                .foregroundStyle(Theme.Colors.accent)
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                }

                VStack(spacing: 0) {
                    SectionHeader(title: "Paso a paso")
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, guide in
                        GuideRow(guide: guide, open: isSingle).staggeredAppear(index + 1)
                    }
                }
                Text("Los menús de cada app pueden cambiar con sus versiones.")
                    .font(.sarrio(13))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GuideRow: View {
    var guide: AppGuidesView.Guide
    @State private var open: Bool

    init(guide: AppGuidesView.Guide, open: Bool = false) {
        self.guide = guide
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button {
                withAnimation(Theme.Motion.spring) { open.toggle() }
            } label: {
                HStack {
                    Text(guide.app)
                        .font(.sarrio(17, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Theme.Colors.accent)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: open)
            if open {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Text("\(index + 1)")
                                .font(.sarrio(15, .bold).monospacedDigit())
                                .foregroundStyle(Theme.Colors.accent)
                                .frame(width: 16, alignment: .leading)
                            Text(step)
                                .font(.sarrio(15))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let note = guide.note {
                        Text(note)
                            .font(.sarrio(13))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, Theme.Spacing.m)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
    }
}
