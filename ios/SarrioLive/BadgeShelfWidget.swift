import SwiftUI
import UIKit
import WidgetKit

// MARK: - Línea de tiempo

struct BadgeShelfEntry: TimelineEntry {
    var date: Date
    var badges: [WidgetSnapshot.BadgeEntry]
    var earned: Int
    var total: Int
}

/// Una sola entrada: la app vuelve a cargar el widget cuando cambian tus emblemas.
struct BadgeShelfProvider: TimelineProvider {
    func placeholder(in context: Context) -> BadgeShelfEntry {
        BadgeShelfEntry(date: Date(), badges: [], earned: 0, total: 0)
    }

    func getSnapshot(in context: Context, completion: @escaping (BadgeShelfEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BadgeShelfEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> BadgeShelfEntry {
        let snapshot = WidgetShared.load()
        return BadgeShelfEntry(date: Date(), badges: snapshot?.badges ?? [], earned: snapshot?.earnedBadges ?? 0,
                               total: snapshot?.totalBadges ?? 0)
    }
}

// MARK: - Vista: la vitrina de nogal

/// Tus 4 mejores emblemas en una vitrina de nogal: un foco cálido sobre cada medalla, la balda con
/// canto de latón y una placa dorada con el nombre, tras un cristal. Dibujada para 338 × 158 y escalada
/// al tamaño del widget.
struct BadgeShelfView: View {
    var entry: BadgeShelfEntry

    private static let gold = Color(red: 0.906, green: 0.78, blue: 0.494)

    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / 338
            let plankTop = geo.size.height * 104 / 158
            let medal = 66 * k
            let slots = 4
            let columnWidth = (geo.size.width - 20 * k) / CGFloat(slots)
            ZStack(alignment: .topLeading) {
                // Focos: un cono de luz cálida sobre cada hueco
                ForEach(0 ..< slots, id: \.self) { i in
                    Ellipse()
                        .fill(RadialGradient(colors: [Color(red: 1, green: 0.84, blue: 0.59).opacity(0.22), .clear],
                                             center: .center, startRadius: 0, endRadius: 60 * k))
                        .frame(width: 120 * k, height: 180 * k)
                        .position(x: 10 * k + columnWidth * (CGFloat(i) + 0.5), y: 30 * k)
                }
                Text("VITRINA")
                    .font(.sarrio(9.5 * k, .semibold)).tracking(1.6 * k)
                    .foregroundStyle(Self.gold.opacity(0.9))
                    .frame(width: geo.size.width - 28 * k, alignment: .leading)
                    .position(x: geo.size.width / 2, y: 15 * k)
                if entry.total > 0 {
                    Text("\(entry.earned) de \(entry.total)")
                        .font(.sarrio(10.5 * k, .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: geo.size.width - 28 * k, alignment: .trailing)
                        .position(x: geo.size.width / 2, y: 15 * k)
                }
                // Las medallas de pie sobre la balda, con su sombra de contacto
                ForEach(Array(entry.badges.prefix(slots).enumerated()), id: \.offset) { i, badge in
                    let x = 10 * k + columnWidth * (CGFloat(i) + 0.5)
                    Ellipse()
                        .fill(.black.opacity(0.6))
                        .frame(width: 44 * k, height: 7 * k)
                        .blur(radius: 2.5 * k)
                        .position(x: x, y: plankTop - 1 * k)
                    medalImage(badge)
                        .frame(width: medal, height: medal)
                        .position(x: x, y: plankTop - medal / 2)
                    Text(badge.name)
                        .font(.sarrio(8.6 * k, .semibold))
                        .foregroundStyle(Color(red: 0.23, green: 0.16, blue: 0.06))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 5 * k).padding(.vertical, 2 * k)
                        .background(LinearGradient(colors: [Self.gold, Color(red: 0.72, green: 0.57, blue: 0.25)], startPoint: .top, endPoint: .bottom),
                                    in: RoundedRectangle(cornerRadius: 2 * k))
                        .shadow(color: .black.opacity(0.4), radius: 0.5, y: 1)
                        .frame(maxWidth: columnWidth - 4 * k)
                        .position(x: x, y: plankTop + 12 * k + 14 * k)
                }
                if entry.badges.isEmpty {
                    Text("Tu primer emblema irá aquí")
                        .font(.sarrio(12 * k, .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .position(x: geo.size.width / 2, y: plankTop - 30 * k)
                }
                // La balda: canto de latón arriba y madera debajo
                Rectangle()
                    .fill(LinearGradient(stops: [
                        .init(color: Color(red: 0.79, green: 0.60, blue: 0.32), location: 0),
                        .init(color: Color(red: 0.65, green: 0.48, blue: 0.23), location: 0.18),
                        .init(color: Color(red: 0.43, green: 0.29, blue: 0.13), location: 0.19),
                        .init(color: Color(red: 0.29, green: 0.19, blue: 0.09), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    .frame(width: geo.size.width, height: 12 * k)
                    .shadow(color: .black.opacity(0.55), radius: 5 * k, y: 6 * k)
                    .position(x: geo.size.width / 2, y: plankTop + 6 * k)
                    .zIndex(-1)
                // El cristal: un reflejo en diagonal
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.08), location: 0),
                    .init(color: .white.opacity(0), location: 0.28),
                    .init(color: .white.opacity(0), location: 0.6),
                    .init(color: .white.opacity(0.05), location: 0.72),
                    .init(color: .white.opacity(0), location: 0.85),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)
            }
        }
        .containerBackground(for: .widget) { WalnutBackground() }
        .widgetURL(URL(string: "sarrio://badges"))
    }

    @ViewBuilder private func medalImage(_ badge: WidgetSnapshot.BadgeEntry) -> some View {
        if let url = WidgetShared.file(badge.image), let image = UIImage(contentsOfFile: url.path()) {
            Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Circle().fill(Self.gold.opacity(0.3))
        }
    }
}

/// El fondo de nogal: madera oscura con su veta y algo más oscura abajo.
private struct WalnutBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.227, green: 0.149, blue: 0.094), Color(red: 0.165, green: 0.102, blue: 0.063),
                                    Color(red: 0.11, green: 0.067, blue: 0.039)], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                // La veta: líneas verticales finas, unas más claras y otras más oscuras
                var x: CGFloat = 0
                var i = 0
                while x < size.width {
                    let light = i % 3 != 1
                    let rect = CGRect(x: x, y: 0, width: light ? 2 : 1, height: size.height)
                    context.fill(Path(rect), with: .color(light ? .white.opacity(0.018) : .black.opacity(0.05)))
                    x += light ? 7 : 10
                    i += 1
                }
            }
        }
    }
}

// MARK: - Widget

struct BadgeShelfWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.shelfKind, provider: BadgeShelfProvider()) { entry in
            BadgeShelfView(entry: entry)
        }
        .configurationDisplayName("Vitrina")
        .description("Tus mejores emblemas.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
