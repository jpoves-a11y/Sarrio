import SwiftUI
import UniformTypeIdentifiers

/// Todas las formas de meter rutas en Sarrio, en un sitio, con las preguntas frecuentes debajo.
/// Se abre con el + de Cumbres, desde el estado vacío y desde Ajustes.
struct AddRoutesView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFiles = false
    @State private var choosingPlanned = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Añadir rutas")
                            .font(.sarrio(28, .bold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Text("Buscamos las cumbres en cada salida con GPS.")
                            .font(.sarrio(15))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    section("Planificar", index: 1) {
                        Button(action: openDesigner) {
                            RouteSourceRow(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "Planificar una ruta",
                                           detail: "Eliges desde dónde sales y las cimas; la trazamos por senderos de OpenStreetMap.") { chevron }
                        }
                        .buttonStyle(.plain)
                    }

                    if HealthKitService.isAvailable || store.polarAvailable {
                        section("Automático", index: 1) {
                            if HealthKitService.isAvailable { healthRow }
                            if store.polarAvailable { polarRow }
                        }
                    }

                    section("Tu historial", index: 2) {
                        NavigationLink {
                            StravaExportGuideView { dismiss() }
                        } label: {
                            RouteSourceRow(icon: "archivebox", title: "Historial de Strava", detail: "Todas tus salidas, con el ZIP de tu cuenta.") { chevron }
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isImportingStravaExport)
                    }

                    section("Una o varias rutas", index: 3) {
                        Button { choosingFiles = true } label: {
                            RouteSourceRow(icon: "doc.badge.plus", title: "Elegir archivos", detail: "GPX, FIT o TCX, uno o varios. Con uno solo te preguntamos si la has hecho o la quieres hacer.") { chevron }
                        }
                        .buttonStyle(.plain)
                        Button { choosingPlanned = true } label: {
                            RouteSourceRow(icon: "map", title: "Ruta para hacer", detail: "Un GPX de Wikiloc, Komoot… para tenerla a mano, con sus cimas y el tiempo estimado.") { chevron }
                        }
                        .buttonStyle(.plain)
                        .fileImporter(isPresented: $choosingPlanned, allowedContentTypes: [.gpx, .fit, .tcx, .xml], allowsMultipleSelection: false) { result in
                            guard case let .success(urls) = result, let url = urls.first else { return }
                            dismiss()
                            Task { await plannedRoutes.save(fileAt: url) }
                        }
                        NavigationLink { AppGuidesView(onDesign: openDesigner) } label: {
                            RouteSourceRow(icon: "square.and.arrow.up", title: "Desde otra app",
                                           detail: "Garmin, Suunto, COROS… Wikiloc y Komoot, gratis desde el ordenador.") { chevron }
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Text("Preguntas frecuentes")
                            .font(.sarrio(20, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .padding(.top, Theme.Spacing.m)
                        FAQList()
                    }
                    .staggeredAppear(4)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .background(Theme.Colors.page)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }.font(.sarrio(16, .semibold))
                }
            }
            .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.gpx, .fit, .tcx, .xml, .zip], allowsMultipleSelection: true) { result in
                guard case let .success(urls) = result, !urls.isEmpty else { return }
                dismiss()
                Task { await store.importFiles(urls) }
            }
        }
    }

    /// El diseñador, cuando se haya cerrado esta hoja (no se puede abrir otra pantalla encima).
    private func openDesigner() {
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            plannedRoutes.plannerRequest = .init()
        }
    }

    // MARK: Filas

    private var healthRow: some View {
        RouteSourceRow(icon: "heart", title: "Apple Health", detail: "Lo que grabes entra solo, también tu historial.") {
            if store.healthConnected {
                connectedButton("Sincronizar", busy: store.isSyncingHealth) {
                    dismiss()
                    Task { await store.syncHealth() }
                }
            } else {
                connectButton { Task { await store.connectHealth() } }
            }
        }
    }

    private var polarRow: some View {
        RouteSourceRow(icon: "dot.radiowaves.left.and.right", title: "Polar", detail: "Lo que sincronices con Flow, de los últimos 30 días.") {
            if store.polarConnected {
                connectedButton("Traer", busy: store.isSyncingPolar) {
                    dismiss()
                    Task { await store.syncPolar() }
                }
            } else {
                connectButton { Task { await store.connectPolar() } }
            }
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Theme.Colors.textSecondary)
    }

    private func connectButton(action: @escaping () -> Void) -> some View {
        Button("Conectar", action: action)
            .font(.sarrio(14, .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .buttonStyle(.plain)
    }

    /// «Conectado ✓» y, debajo, la acción para sincronizar ya.
    private func connectedButton(_ title: String, busy: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Label("Conectado", systemImage: "checkmark")
                .font(.sarrio(13, .semibold))
                .foregroundStyle(Theme.Colors.accent)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button(title, action: action)
                    .font(.sarrio(13, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .buttonStyle(.plain)
            }
        }
    }

    private func section(_ title: String, index: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            SectionHeader(title: title)
            content()
        }
        .staggeredAppear(index)
    }
}

/// Fila de una forma de importar: icono fino, nombre, para qué sirve y su acción a la derecha.
private struct RouteSourceRow<Trailing: View>: View {
    var icon: String
    var title: String
    var detail: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(detail)
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            trailing()
        }
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
    }
}
