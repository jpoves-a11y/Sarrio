import SarrioKit
import SwiftUI
import UniformTypeIdentifiers

/// Añadir rutas, en tres bloques que llenan la pantalla: diseñar una ruta, importar rutas para hacer
/// e importar las ya hechas. Se abre con el + de Cumbres, desde el estado vacío y desde Ajustes.
struct AddRoutesView: View {
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Añadir rutas")
                    .font(.sarrio(28, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.bottom, 4)
                Button(action: openDesigner) {
                    AddRoutesBlock(title: "Diseña tu ruta", detail: "Por senderos, con su terreno, desnivel y desde dónde salir.") {
                        RouteDesignIcon()
                    }
                }
                .buttonStyle(.pressableCard)
                .staggeredAppear(1)
                NavigationLink { PlannedImportView(close: { dismiss() }, onDesign: openDesigner) } label: {
                    AddRoutesBlock(title: "Importar rutas para hacer", detail: "Un GPX de Wikiloc, Komoot u otra app.") {
                        ImportPlannedIcon()
                    }
                }
                .buttonStyle(.pressableCard)
                .staggeredAppear(2)
                NavigationLink { DoneImportView(close: { dismiss() }) } label: {
                    AddRoutesBlock(title: "Importar rutas ya hechas", detail: "Apple Health, Polar, tu historial de Strava o archivos del reloj.") {
                        FinishFlagsIcon()
                    }
                }
                .buttonStyle(.pressableCard)
                .staggeredAppear(3)
                NavigationLink { FAQScreen() } label: {
                    Text("Preguntas frecuentes")
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.Colors.page)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }.font(.sarrio(16, .semibold))
                }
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
}

/// Uno de los tres bloques: el icono grande y, debajo, su nombre y lo que trae.
private struct AddRoutesBlock<Icon: View>: View {
    var title: String
    var detail: String
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        VStack(spacing: 10) {
            icon()
                .frame(width: 72, height: 72)
                .foregroundStyle(Theme.Colors.accent)
            Text(title)
                .font(.sarrio(21, .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.sarrio(14))
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.groupedBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
    }
}

// MARK: - Rutas para hacer

/// El bloque del medio: elegir el archivo, o cómo sacarlo de Wikiloc, Komoot u otra app.
private struct PlannedImportView: View {
    var close: () -> Void
    var onDesign: () -> Void
    @Environment(LibraryStore.self) private var store
    @State private var choosing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                Text("Rutas para hacer")
                    .font(.sarrio(28, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                VStack(spacing: 0) {
                    Button { choosing = true } label: {
                        RouteSourceRow(icon: "doc.badge.plus", title: "Elegir un archivo", detail: "GPX, FIT o TCX.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    NavigationLink { AppGuidesView(onDesign: onDesign, only: ["Wikiloc"]) } label: {
                        RouteSourceRow(icon: "mountain.2", title: "Desde Wikiloc", detail: "Gratis desde el ordenador.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    NavigationLink { AppGuidesView(onDesign: onDesign, only: ["Komoot"]) } label: {
                        RouteSourceRow(icon: "map", title: "Desde Komoot", detail: "Gratis desde el ordenador.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    NavigationLink { AppGuidesView(onDesign: onDesign) } label: {
                        RouteSourceRow(icon: "square.and.arrow.up", title: "Desde otra app", detail: "AllTrails, Outdooractive…") { Chevron() }
                    }
                    .buttonStyle(.plain)
                }
                .staggeredAppear(1)
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.gpx, .fit, .tcx, .xml], allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            close()
            Task { await store.importFile(at: url, as: .planned) }
        }
    }
}

// MARK: - Rutas ya hechas

/// El bloque de abajo: lo automático (Apple Health, Polar), el historial de Strava y los archivos.
private struct DoneImportView: View {
    var close: () -> Void
    @Environment(LibraryStore.self) private var store
    @State private var choosing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                Text("Rutas ya hechas")
                    .font(.sarrio(28, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)

                if HealthKitService.isAvailable || store.polarAvailable {
                    section("Automático", index: 1) {
                        if HealthKitService.isAvailable { healthRow }
                        if store.polarAvailable { polarRow }
                    }
                }

                section("Tu historial", index: 2) {
                    NavigationLink {
                        StravaExportGuideView { close() }
                    } label: {
                        RouteSourceRow(icon: "archivebox", title: "Historial de Strava", detail: "Todas tus salidas, con el ZIP de tu cuenta.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isImportingStravaExport)
                }

                section("Archivos", index: 3) {
                    Button { choosing = true } label: {
                        RouteSourceRow(icon: "doc.badge.plus", title: "Elegir archivos", detail: "GPX, FIT o TCX, uno o varios.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    NavigationLink { AppGuidesView(only: ["Garmin Connect", "Suunto", "COROS", "Polar Flow"]) } label: {
                        RouteSourceRow(icon: "square.and.arrow.up", title: "Desde tu reloj", detail: "Garmin, Suunto, COROS o Polar.") { Chevron() }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.gpx, .fit, .tcx, .xml, .zip], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            close()
            Task { await store.importFiles(urls) }
        }
    }

    private var healthRow: some View {
        RouteSourceRow(icon: "heart", title: "Apple Health", detail: "Lo que grabes entra solo, también tu historial.") {
            if store.healthConnected {
                connectedButton("Sincronizar", busy: store.isSyncingHealth) {
                    close()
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
                    close()
                    Task { await store.syncPolar() }
                }
            } else {
                connectButton { Task { await store.connectPolar() } }
            }
        }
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

// MARK: - Preguntas frecuentes

private struct FAQScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Preguntas frecuentes")
                    .font(.sarrio(28, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                FAQList()
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Filas

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Theme.Colors.textSecondary)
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
