import SarrioKit
import SwiftUI

/// El terreno de una ruta diseñada, de sus estadísticas guardadas: avisos, tipo de camino,
/// superficie, dificultad, pendiente, rutas señalizadas y lo que hay en el camino.
struct RouteStatsSection: View {
    var stats: RouteStats

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if !stats.warnings.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    SectionHeader(title: "Avisos")
                    ForEach(stats.warnings, id: \.self) { warning in
                        Label {
                            Text(warning)
                                .font(.sarrio(14, .medium))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.Colors.accent)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                SectionHeader(title: "Terreno")
                if let min = stats.minElevation, let max = stats.maxElevation {
                    HStack(spacing: Theme.Spacing.l) {
                        figure("\(min.groupedInteger) m", "mínima")
                        figure("\(max.groupedInteger) m", "máxima")
                        figure("\(stats.loss.groupedInteger) m", "bajada")
                    }
                }
                bar("Tipo de camino", stats.kinds.compactMap { key, meters in
                    WayKind(rawValue: key).map { BreakdownBar.Item(label: $0.title, meters: meters, color: $0.color) }
                })
                bar("Superficie", stats.surfaces.compactMap { key, meters in
                    Surface(rawValue: key).map { BreakdownBar.Item(label: $0.title, meters: meters, color: $0.color) }
                })
                bar("Dificultad", stats.difficulties.map { key, meters in
                    let difficulty = Int(key.dropFirst()).flatMap(TrailDifficulty.init(rawValue:))
                    return BreakdownBar.Item(label: difficulty.label, meters: meters, color: difficulty.color)
                }.sorted { $0.label < $1.label })
                bar("Pendiente", [
                    ("flat", "Menos del 5 %", SlopeClass.flat), ("easy", "5-10 %", SlopeClass.easy),
                    ("moderate", "10-20 %", SlopeClass.moderate), ("hard", "20-30 %", SlopeClass.hard),
                    ("veryHard", "Más del 30 %", SlopeClass.veryHard),
                ].compactMap { key, label, slope in
                    stats.slopes[key].flatMap { $0 > 0 ? BreakdownBar.Item(label: label, meters: $0, color: slope.color) : nil }
                }, sorted: false)
                if stats.privateMeters > 0 {
                    Label("\(RouteFormat.distance(stats.privateMeters)) por caminos privados", systemImage: "hand.raised")
                        .font(.sarrio(14, .medium))
                        .foregroundStyle(Color(uiColor: DesignerPalette.restricted))
                }
            }

            if !stats.markedRoutes.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    SectionHeader(title: "Rutas señalizadas")
                    ForEach(stats.markedRoutes.sorted { $0.value > $1.value }, id: \.key) { label, meters in
                        HStack {
                            Image(systemName: "signpost.right.and.left").foregroundStyle(Theme.Colors.accent)
                            Text(label).font(.sarrio(15, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                            Spacer()
                            Text(RouteFormat.distance(meters)).font(.sarrio(14, .bold).monospacedDigit())
                        }
                    }
                }
            }

            if !stats.places.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    SectionHeader(title: "En el camino")
                    ForEach(Array(stats.places.enumerated()), id: \.offset) { _, place in
                        let kind = TrailPlace.Kind(rawValue: place.kind)
                        HStack {
                            Text(place.name.map { "\($0) · \(kind?.title.lowercased() ?? "")" } ?? kind?.title ?? "")
                                .font(.sarrio(14))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Text("km \(String(format: "%.1f", place.km).replacingOccurrences(of: ".", with: ","))")
                                .font(.sarrio(13, .semibold).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func bar(_ title: String, _ items: [BreakdownBar.Item], sorted: Bool = true) -> some View {
        if !items.isEmpty {
            let ordered = sorted ? items.sorted { $0.meters > $1.meters } : items
            BreakdownBar(title: title, total: ordered.reduce(0) { $0 + $1.meters }, items: ordered)
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.sarrio(17, .bold).monospacedDigit()).foregroundStyle(Theme.Colors.textPrimary)
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
    }
}
