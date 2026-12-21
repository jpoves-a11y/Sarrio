import SwiftUI

/// Conectar un ordenador a la cuenta (como WhatsApp Web): la web de Sarrio enseña un código, en un
/// QR que la cámara del iPhone abre aquí (`sarrio://ordenador?code=…`) o para escribirlo a mano.
/// Antes de aprobar se ve qué navegador es; al aprobar, la web entra sola.
struct ConnectComputerView: View {
    /// El código del QR, si se ha abierto desde la cámara.
    var initialCode: String? = nil
    /// Si se abre como hoja, para cerrarla al terminar.
    var close: (() -> Void)? = nil

    @Environment(\.apiClient) private var api
    @State private var code = ""
    @State private var info: APIClient.WebLoginInfo?
    @State private var looking = false
    @State private var approving = false
    @State private var approved = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    /// Las letras que usa el código (sin 0/O ni 1/I/L).
    private static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    private var normalized: String { String(code.uppercased().filter { Self.alphabet.contains($0) }.prefix(8)) }
    private var webHost: String { api.baseURL.host() ?? api.baseURL.absoluteString }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text("Conectar un ordenador")
                        .font(.sarrio(26, .bold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Abre \(webHost) en el navegador del ordenador y escanea su código con la cámara, o escríbelo aquí.")
                        .font(.sarrio(15))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if approved {
                    done
                } else {
                    codeField
                    if let info { confirmation(info) }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.sarrio(14))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(spacing: 0) {
                    SectionHeader(title: "En el ordenador")
                    ForEach(Array(features.enumerated()), id: \.offset) { index, item in
                        HStack(spacing: Theme.Spacing.m) {
                            Image(systemName: item.icon)
                                .font(.system(size: 17, weight: .light))
                                .foregroundStyle(Theme.Colors.accent)
                                .frame(width: 24)
                            Text(item.text)
                                .font(.sarrio(15))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Theme.Spacing.m)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                        .staggeredAppear(index + 1)
                    }
                }
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar", action: close) }
            }
        }
        .onAppear {
            if let initialCode { code = initialCode } else { focused = true }
        }
        .task(id: normalized) { await lookUp() }
    }

    private let features: [(icon: String, text: String)] = [
        ("archivebox", "Sube el ZIP de tu historial de Strava sin pasarlo al iPhone."),
        ("mountain.2", "Tu biblioteca, tus rutas en 3D y tus logros en pantalla grande."),
        ("person.2", "Tus amigos, sus salidas y tus retos."),
    ]

    private var codeField: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                TextField("", text: $code, prompt: Text("XXXX-XXXX"))
                    .font(.sarrio(30, .semibold).monospacedDigit())
                    .tracking(2)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onChange(of: code) { _, new in
                        // Con guion en medio, como lo enseña la web
                        let clean = String(new.uppercased().filter { Self.alphabet.contains($0) }.prefix(8))
                        let pretty = clean.count > 4 ? "\(clean.prefix(4))-\(clean.dropFirst(4))" : clean
                        if pretty != new { code = pretty }
                    }
                if looking { ProgressView().controlSize(.small) }
            }
            Rectangle()
                .fill(info != nil ? Theme.Colors.accent : Theme.Colors.separator)
                .frame(height: info != nil ? 1.5 : 0.5)
        }
    }

    private func confirmation(_ info: APIClient.WebLoginInfo) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Theme.Colors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.deviceLabel)
                        .font(.sarrio(17, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("quiere entrar en tu cuenta de Sarrio")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Conéctalo solo si es tu ordenador y lo tienes delante.")
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await approve() }
            } label: {
                if approving { ProgressView().tint(.white) } else { Text("Conectar") }
            }
            .buttonStyle(.primary)
            .disabled(approving)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var done: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.Colors.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ordenador conectado")
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text("Ya puedes seguir en el navegador.")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.scale(scale: 0.95).combined(with: .opacity))
    }

    private func lookUp() async {
        let current = normalized
        errorMessage = nil
        guard current.count == 8 else { withAnimation(Theme.Motion.snappy) { info = nil }; return }
        looking = true
        defer { looking = false }
        do {
            let found = try await api.webLogin(code: current)
            guard !Task.isCancelled else { return }
            withAnimation(Theme.Motion.spring) { info = found }
            focused = false
        } catch {
            guard !Task.isCancelled else { return }
            info = nil
            errorMessage = (error as? APIError)?.status == 404
                ? "Ese código no existe o ha caducado. En el ordenador sale uno nuevo cada 5 minutos."
                : error.localizedDescription
        }
    }

    private func approve() async {
        approving = true
        defer { approving = false }
        do {
            try await api.approveWebLogin(code: normalized)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(Theme.Motion.spring) { approved = true }
        } catch {
            errorMessage = (error as? APIError)?.status == 404
                ? "El código ha caducado. Escanea el nuevo que sale en el ordenador."
                : error.localizedDescription
        }
    }
}

/// `sarrio://ordenador?code=…`: el QR de la web, abierto con la cámara.
struct ComputerLoginLink: Identifiable, Hashable {
    var code: String
    var id: String { code }
}
