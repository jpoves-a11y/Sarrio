import AppIntents
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Configuración

enum PeakChoice: String, AppEnum {
    case highest, favorite

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Cima")
    static let caseDisplayRepresentations: [PeakChoice: DisplayRepresentation] = [
        .highest: "Tu cima más alta",
        .favorite: "Tu pico favorito",
    ]
}

struct PeakFlightIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Vuelo 3D"
    static let description = IntentDescription("Tu cima en 3D.")

    @Parameter(title: "Cima", default: .highest)
    var choice: PeakChoice
}

// MARK: - Línea de tiempo

struct PeakFlightEntry: TimelineEntry {
    struct Stats: Sendable {
        var peaks: Int
        var ascents: Int
        var gain: Double
    }

    var date: Date
    var choice: PeakChoice
    var peak: WidgetSnapshot.PeakEntry?
    /// La vista de esta hora (nombre de archivo en el App Group).
    var image: String?
    var stats: Stats
}

/// Una vista distinta cada hora: la cámara da la vuelta a la cima a lo largo del día.
struct PeakFlightProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PeakFlightEntry {
        PeakFlightEntry(date: Date(), choice: .highest, peak: nil, image: nil, stats: .init(peaks: 0, ascents: 0, gain: 0))
    }

    func snapshot(for configuration: PeakFlightIntent, in context: Context) async -> PeakFlightEntry {
        entries(for: configuration.choice, count: 1).first ?? placeholder(in: context)
    }

    func timeline(for configuration: PeakFlightIntent, in context: Context) async -> Timeline<PeakFlightEntry> {
        let entries = entries(for: configuration.choice, count: 8)
        // Sin vistas aún (la app las prepara al abrirse): se vuelve a mirar en una hora
        if entries.first?.image == nil {
            return Timeline(entries: entries, policy: .after(Date().addingTimeInterval(3_600)))
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func entries(for choice: PeakChoice, count: Int) -> [PeakFlightEntry] {
        let snapshot = WidgetShared.load()
        let peak = choice == .favorite ? (snapshot?.favorite ?? snapshot?.highest) : snapshot?.highest
        let stats = PeakFlightEntry.Stats(peaks: snapshot?.peaks ?? 0, ascents: snapshot?.ascents ?? 0, gain: snapshot?.gain ?? 0)
        let images = peak?.images ?? []
        let now = Date()
        guard !images.isEmpty else { return [PeakFlightEntry(date: now, choice: choice, peak: peak, image: nil, stats: stats)] }
        let calendar = Calendar.current
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        // Cada hora del día tiene su rumbo: la vuelta sigue donde iba aunque se recargue el widget
        let hour = calendar.component(.hour, from: now)
        return (0 ..< count).map { k in
            PeakFlightEntry(date: k == 0 ? now : hourStart.addingTimeInterval(Double(k) * 3_600), choice: choice, peak: peak,
                            image: images[(hour + k) % images.count], stats: stats)
        }
    }
}

// MARK: - Vista

struct PeakFlightView: View {
    var entry: PeakFlightEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if entry.image != nil {
                // La bandera en la cima: la cámara la deja siempre en el mismo sitio de la vista
                GeometryReader { geo in
                    SummitFlagMark()
                        .frame(width: 18, height: 26)
                        .position(x: geo.size.width / 2 + 6, y: geo.size.height * 0.34 - 12)
                }
            }
            LinearGradient(colors: [.clear, .clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.choice == .favorite ? "TU PICO FAVORITO" : "TU CIMA MÁS ALTA")
                    .font(.sarrio(9, .semibold)).tracking(1.1)
                    .foregroundStyle(.white.opacity(0.8))
                if let peak = entry.peak {
                    nameLine(peak)
                    if family == .systemMedium { stats.padding(.top, 5) }
                } else {
                    Text("Abre Sarrio para ver tu cima")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 11)
            // Créditos del mapa, discretos arriba
            Text("© Mapbox © OpenStreetMap")
                .font(.sarrio(6.5, .medium))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 12).padding(.top, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .containerBackground(for: .widget) { background }
        .widgetURL(entry.peak.flatMap { URL(string: "sarrio://peak/\($0.id)") })
    }

    @ViewBuilder private var background: some View {
        if let name = entry.image, let url = WidgetShared.file(name), let image = UIImage(contentsOfFile: url.path()) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            LinearGradient(colors: [Color(red: 0.31, green: 0.51, blue: 0.75), Color(red: 0.16, green: 0.24, blue: 0.20)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    @ViewBuilder private func nameLine(_ peak: WidgetSnapshot.PeakEntry) -> some View {
        if entry.choice == .favorite {
            Text(peak.name)
                .font(.sarrio(17, .semibold))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
            Text(subtitle(peak))
                .font(.sarrio(11.5, .semibold))
                .foregroundStyle(.white.opacity(0.8))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(peak.name)
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.7)
                if let ele = peak.ele {
                    Text("\(Self.grouped(ele)) m")
                        .font(.sarrio(12, .bold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
        }
    }

    private func subtitle(_ peak: WidgetSnapshot.PeakEntry) -> String {
        let times = peak.ascents == 1 ? "1 subida" : "\(peak.ascents) subidas"
        return peak.ele.map { "\(times) · \(Self.grouped($0)) m" } ?? times
    }

    private var stats: some View {
        HStack(spacing: 16) {
            stat("\(entry.stats.peaks)", "PICOS")
            stat("\(entry.stats.ascents)", "ASCENSIONES")
            stat(Self.grouped(entry.stats.gain), "DESNIVEL", unit: "m")
        }
    }

    private func stat(_ value: String, _ label: String, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.sarrio(13, .semibold).monospacedDigit()).foregroundStyle(.white)
                if let unit { Text(unit).font(.sarrio(9, .medium)).foregroundStyle(.white.opacity(0.7)) }
            }
            Text(label).font(.sarrio(7.5, .medium)).tracking(0.7).foregroundStyle(.white.opacity(0.68))
        }
        .minimumScaleFactor(0.8)
    }

    private static func grouped(_ value: Double) -> String {
        Int(value.rounded()).formatted(.number.grouping(.automatic).locale(Locale(identifier: "es_ES")))
    }
}

/// La bandera de cumbre: el mástil blanco y el banderín en el color de acento.
private struct SummitFlagMark: View {
    var body: some View {
        Canvas { context, size in
            let sx = size.width / 18, sy = size.height / 26
            var pole = Path()
            pole.move(to: CGPoint(x: 3 * sx, y: 25 * sy))
            pole.addLine(to: CGPoint(x: 3 * sx, y: 2 * sy))
            context.stroke(pole, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            var pennant = Path()
            pennant.move(to: CGPoint(x: 3 * sx, y: 2.5 * sy))
            pennant.addLine(to: CGPoint(x: 15 * sx, y: 6.5 * sy))
            pennant.addLine(to: CGPoint(x: 3 * sx, y: 10.5 * sy))
            pennant.closeSubpath()
            context.fill(pennant, with: .color(Color("AccentColor")))
            context.stroke(pennant, with: .color(.white), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
        .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
    }
}

// MARK: - Widget

struct PeakFlightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShared.peakKind, intent: PeakFlightIntent.self, provider: PeakFlightProvider()) { entry in
            PeakFlightView(entry: entry)
        }
        .configurationDisplayName("Vuelo 3D")
        .description("Tu cima más alta o tu pico favorito, en 3D.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
