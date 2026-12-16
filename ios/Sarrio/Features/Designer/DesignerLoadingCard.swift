import SwiftUI

/// Flota sobre el mapa mientras se carga una zona: qué se está haciendo, cuánto lleva (segundos de
/// espera, o los MB descargados de los que ocupa) y una barra.
struct DesignerLoadingCard: View {
    var loading: DesignerLoading

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            Card(elevation: .high) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Text(title)
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Spacing.s)
                    if let figure = figure(at: context.date) {
                        Text(figure)
                            .font(.sarrio(14, .semibold).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .minimumScaleFactor(0.7)
                            .contentTransition(.numericText())
                    }
                }
                LoadingBar(fraction: fraction)
                if let detail = detail(at: context.date) {
                    Text(detail)
                        .font(.sarrio(13))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var title: String {
        switch loading {
        case .starting: "Preparando la zona"
        case .trails(.waiting): "Pidiendo los senderos a OpenStreetMap"
        case .trails(.retrying): "OpenStreetMap está saturado"
        case .trails(.downloading): "Descargando los senderos"
        case .relief: "Leyendo el relieve"
        case .network: "Preparando la red de senderos"
        }
    }

    /// Lo que va a la derecha del título: segundos, MB o teselas.
    private func figure(at now: Date) -> String? {
        switch loading {
        case let .trails(.waiting(since)):
            return "\(max(0, Int(now.timeIntervalSince(since)))) s"
        case let .trails(.retrying(at, _)):
            return "otra vez en \(max(0, Int(at.timeIntervalSince(now).rounded(.up)))) s"
        case let .trails(.downloading(received, expected)):
            guard let expected else { return "\(Self.megabytes(received)) MB" }
            return "\(Self.megabytes(received)) de \(Self.megabytes(max(expected, received))) MB"
        case let .relief(done, total) where total > 0:
            return "\(done) de \(total)"
        default:
            return nil
        }
    }

    /// Lo lleno de la barra; nil si no se sabe cuánto falta (va y viene).
    private var fraction: Double? {
        switch loading {
        case let .trails(.downloading(received, expected?)):
            return Double(received) / Double(max(expected, received, 1))
        case let .relief(done, total) where total > 0:
            return Double(done) / Double(total)
        default:
            return nil
        }
    }

    private func detail(at now: Date) -> String? {
        switch loading {
        case let .trails(.waiting(since)) where now.timeIntervalSince(since) >= 4:
            "Sus servidores van con cola y tardan en empezar a mandar (suele ser menos de un minuto). Después quedan guardados en el iPhone."
        case let .trails(.retrying(_, attempt)):
            "Se vuelve a probar solo (intento \(attempt)). Lo ya descargado no se pierde."
        default:
            nil
        }
    }

    /// «0,4», «1,3», «12» (MB de 1.000.000 bytes, como los cuenta iOS).
    static func megabytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / 1_000_000
        if value >= 10 { return "\(Int(value.rounded()))" }
        return String(format: "%.1f", max(value, bytes > 0 ? 0.1 : 0)).replacingOccurrences(of: ".", with: ",")
    }
}

/// Una barra fina: llena hasta `fraction` o, sin saber cuánto falta, un tramo que va y viene.
private struct LoadingBar: View {
    var fraction: Double?
    @State private var sweep = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.Colors.accent.opacity(0.15))
                if let fraction {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.Colors.accent)
                        .frame(width: max(4, geo.size.width * min(max(fraction, 0), 1)))
                        .animation(Theme.Motion.spring, value: fraction)
                } else {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.Colors.accent)
                        .frame(width: geo.size.width * 0.3)
                        .offset(x: sweep ? geo.size.width * 0.7 : 0)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: sweep)
                        .onAppear { sweep = true }
                        .onDisappear { sweep = false }
                }
            }
        }
        .frame(height: 4)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .accessibilityHidden(true)
    }
}
