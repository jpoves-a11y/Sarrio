import SwiftUI

/// Tus cifras en un solo bloque: cimas, desnivel y salidas de siempre o del año, con sus barras (por
/// año o por mes) y el acceso a las estadísticas completas.
struct ProfileFigures: View {
    enum Period: Hashable { case always, year }

    @Environment(\.apiClient) private var api
    @Environment(LibraryStore.self) private var library
    @State private var period: Period = .always
    @State private var always: UserStats?
    @State private var thisYear: UserStats?
    private let year = Calendar.current.component(.year, from: .now)

    private static let months = ["E", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                tab("Siempre", .always)
                tab(String(year), .year)
                Spacer(minLength: Theme.Spacing.s)
                NavigationLink { StatsView() } label: {
                    HStack(spacing: 3) {
                        Text("Estadísticas").font(.sarrio(14, .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.Colors.accent)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                figure(peaks, "cimas")
                figure(gain, "m D+")
                figure(outings, "salidas")
            }
            .animation(Theme.Motion.spring, value: period)
            bars
        }
        .padding(.top, Theme.Spacing.m)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
        .sensoryFeedback(.selection, trigger: period)
        .task { always = try? await api.stats(year: nil) }
        .task { thisYear = try? await api.stats(year: year) }
    }

    // MARK: Pestañas

    private func tab(_ title: String, _ value: Period) -> some View {
        Button {
            withAnimation(Theme.Motion.snappy) { period = value }
        } label: {
            Text(title.uppercased())
                .font(.sarrio(12, .semibold))
                .tracking(1.4)
                .foregroundStyle(period == value ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Theme.Colors.accent).frame(height: 2).opacity(period == value ? 1 : 0)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(period == value ? .isSelected : [])
    }

    // MARK: Cifras

    private var totals: UserStats.Totals? { period == .always ? always?.totals : thisYear?.totals }

    private var peaks: String {
        if let totals { return totals.uniquePeaks.groupedInteger }
        return period == .always ? (library.library?.summary.uniquePeaks ?? 0).groupedInteger : "–"
    }

    private var gain: String {
        if let totals { return totals.gain.groupedInteger }
        return period == .always ? library.totalElevationGain.groupedInteger : "–"
    }

    private var outings: String { totals.map { $0.activities.groupedInteger } ?? "–" }

    private func figure(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.sarrio(29, .semibold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(unit).font(.sarrio(12)).foregroundStyle(Theme.Colors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Barras

    /// Siempre: el desnivel de cada año (los ocho últimos). El año: el de cada mes.
    private var series: [(label: String, value: Double, current: Bool)] {
        switch period {
        case .always:
            let years = (always?.yearly ?? []).sorted { $0.year < $1.year }.suffix(8)
            return years.map { (String($0.year), $0.gain, $0.year == year) }
        case .year:
            let month = Calendar.current.component(.month, from: .now)
            let byMonth = Dictionary((thisYear?.monthly ?? []).map { ($0.month, $0.gain) }, uniquingKeysWith: +)
            return (1 ... 12).map { (Self.months[$0 - 1], byMonth[$0] ?? 0, $0 == month) }
        }
    }

    @ViewBuilder private var bars: some View {
        let items = series
        let top = max(1, items.map(\.value).max() ?? 1)
        if items.count >= 2 {
            HStack(alignment: .bottom, spacing: period == .year ? 5 : 9) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 5) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(item.current ? Theme.Colors.accent : Theme.Colors.textSecondary.opacity(0.22))
                            .frame(height: max(2, 50 * item.value / top))
                        Text(item.label)
                            .font(.sarrio(10).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 70)
            .animation(Theme.Motion.spring, value: period)
            .accessibilityHidden(true)
        }
    }
}
