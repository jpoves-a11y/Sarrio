import SarrioKit
import SwiftUI

/// El pico que has tocado en «Picos a la vista»: su vuelo en 3D (girando alrededor de la cima,
/// empezando desde el lado por el que lo miras) y sus cifras: altitud, distancia y rumbo desde donde
/// estás, y tus subidas.
struct PeakSightSheet: View {
    let sighted: Panorama.SightedPeak
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    private var peak: PeakRef { PeakRef(sighted.peak) }
    private var group: PeakGroup? { library.peakGroups.first { $0.id == sighted.id } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    // El vuelo: la cima en 3D, vista primero desde donde estás
                    Terrain3DView(center: peak.coordinate, distance: 2_600, summits: [peak], orbit: true, interactive: true,
                                  heading: sighted.azimuth)
                        .frame(height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                        .elevation(.high)
                        .staggeredAppear(0)

                    VStack(alignment: .leading, spacing: 4) {
                        Text((peak.range ?? "Pico").uppercased())
                            .font(.statLabel).tracking(1.2)
                            .foregroundStyle(Theme.Colors.accent)
                        Text(peak.displayName)
                            .font(.sarrio(28, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .staggeredAppear(1)

                    Card(elevation: .medium) {
                        StatRow(stats: [
                            ("Altitud", peak.ele.map(\.groupedInteger) ?? "–", peak.ele == nil ? nil : "m"),
                            ("Distancia", distance, "km"),
                            ("Rumbo", Sight.cardinal(sighted.azimuth), "\(Int(sighted.azimuth.rounded()) % 360)°"),
                        ])
                    }
                    .staggeredAppear(2)

                    history.staggeredAppear(3)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .background(Theme.Colors.page)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Cerrar")
                }
            }
        }
        .presentationDetents([.large])
        .presentationCornerRadius(Theme.Radius.hero)
    }

    private var distance: String {
        (sighted.distance / 1000).formatted(.number.precision(.fractionLength(sighted.distance < 10_000 ? 1 : 0)))
    }

    /// Tus subidas a este pico (y su ficha), o que aún no lo has subido.
    @ViewBuilder
    private var history: some View {
        Card(elevation: .low) {
            SectionHeader(title: "Tus subidas")
            if let group {
                HStack(spacing: Theme.Spacing.m) {
                    PeakBadge(count: group.ascents.count, size: 40, ele: group.peak.ele)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.ascents.count == 1 ? "Subido una vez" : "Subido \(group.ascents.count) veces")
                            .font(.sarrio(16, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                        Text("Última: \(group.lastAscent.formatted(date: .long, time: .omitted))")
                            .font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                NavigationLink { PeakDetailView(group: group) } label: {
                    Label("Ver ficha del pico", systemImage: "arrow.right")
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                        .elevation(.medium)
                }
                .buttonStyle(.pressableCard)
            } else {
                Label("Aún no lo has subido", systemImage: "flag")
                    .font(.sarrio(15, .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
    }
}
