import SwiftUI
import UniformTypeIdentifiers

/// Cómo traer el historial de Strava: el usuario pide la exportación de su cuenta y nos da el ZIP.
/// Sarrio no se conecta a Strava (su API no deja mostrar los datos a los amigos).
/// Se abre dentro de «Añadir rutas»; `done` cierra esa hoja cuando empieza la importación.
struct StravaExportGuideView: View {
    var done: () -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.apiClient) private var api
    @State private var choosing = false

    private let steps: [(icon: String, text: String)] = [
        ("person.crop.circle", "En strava.com, entra en Ajustes › Mi cuenta › Descargar o eliminar tu cuenta y pide tu archivo."),
        ("envelope", "Strava te envía un correo con el enlace al ZIP. Puede tardar unas horas."),
        ("arrow.down.doc", "Descárgalo y elígelo aquí, o compártelo con Sarrio desde Archivos."),
    ]

    var body: some View {
        ScrollView { content }
            .background(Theme.Colors.page)
            .navigationBarTitleDisplayMode(.inline)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Trae tu historial de Strava")
                .font(.sarrio(24, .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.Spacing.s)

            VStack(spacing: 0) {
                SectionHeader(title: "Cómo conseguirlo")
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: Theme.Spacing.m) {
                        Text("\(index + 1)")
                            .font(.sarrio(22, .bold).monospacedDigit())
                            .foregroundStyle(Theme.Colors.accent)
                            .frame(width: 22, alignment: .leading)
                        Text(step.text)
                            .font(.sarrio(15))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: step.icon)
                            .font(.system(size: 17, weight: .light))
                            .foregroundStyle(Theme.Colors.accent)
                    }
                    .padding(.vertical, Theme.Spacing.m)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                    .staggeredAppear(index + 1)
                }
            }

            Text("Si se corta, vuelve a importarlo.")
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button { choosing = true } label: { Label("Elegir el ZIP", systemImage: "doc.zipper") }
                .buttonStyle(.primary)

            // Strava solo deja pedir el archivo desde el ordenador: allí mismo se puede subir
            NavigationLink { ConnectComputerView() } label: {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(Theme.Colors.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("¿Tienes el ZIP en el ordenador?")
                            .font(.sarrio(15, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Text("Súbelo desde \(api.baseURL.host() ?? "la web de Sarrio"): conecta el ordenador con un QR.")
                            .font(.sarrio(14))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .padding(.vertical, Theme.Spacing.s)
            }
            .buttonStyle(.plain)
        }
        .padding(Theme.Spacing.m)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip], allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            done()
            Task { await store.importStravaExport(at: url) }
        }
    }
}
