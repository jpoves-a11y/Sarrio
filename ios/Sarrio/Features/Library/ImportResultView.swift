import SarrioKit
import SwiftUI

/// Hoja que aparece tras importar: celebra las cumbres nuevas o explica que no hubo ninguna.
struct ImportResultView: View {
    var outcome: ActivitySync.Outcome
    @Environment(\.dismiss) private var dismiss
    @State private var revealed = false

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            // Un símbolo fino que sube y aparece, con un filo debajo
            VStack(spacing: 10) {
                Image(systemName: outcome.ascents.isEmpty ? "figure.hiking" : "mountain.2")
                    .font(.system(size: 44, weight: .ultraLight))
                    .foregroundStyle(Theme.Colors.accent)
                    .offset(y: revealed ? 0 : 14)
                    .opacity(revealed ? 1 : 0)
                Rectangle().fill(Theme.Colors.accent).frame(width: revealed ? 48 : 0, height: 1.5)
            }
            .padding(.top, Theme.Spacing.l)

            VStack(spacing: 6) {
                Text(title)
                    .font(.sarrio(24, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
                Text(outcome.activity.displayTitle + " · " + outcome.activity.startAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }

            // Las cifras de la salida, en grande
            let figures = Self.figures(outcome.activity)
            if !figures.isEmpty {
                HStack(spacing: Theme.Spacing.l) {
                    ForEach(Array(figures.enumerated()), id: \.offset) { index, f in
                        VStack(spacing: 2) {
                            Text(f.value)
                                .font(.sarrio(28, .bold).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .minimumScaleFactor(0.6)
                            Text(f.unit)
                                .font(.sarrio(12, .medium))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                        .staggeredAppear(index + 1)
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
            }

            if !outcome.ascents.isEmpty {
                VStack(spacing: Theme.Spacing.s) {
                    ForEach(Array(outcome.ascents.enumerated()), id: \.element.id) { index, ascent in
                        HStack(spacing: Theme.Spacing.m) {
                            PeakBadge(count: 1, size: 38, ele: ascent.peak.ele)
                            Text(ascent.peak.displayName).font(.sarrio(17, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                            Spacer()
                            if let ele = ascent.peak.ele {
                                Text("\(ele.groupedInteger) m").font(.sarrio(17, .bold).monospacedDigit())
                            }
                        }
                        .padding(.vertical, Theme.Spacing.s)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                        .staggeredAppear(index + 2)
                    }
                }
            }

            Spacer(minLength: 0)
            Button("Hecho") { dismiss() }.buttonStyle(.primary)
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Colors.page)
        .sensoryFeedback(.success, trigger: revealed)
        .onAppear { withAnimation(Theme.Motion.spring.delay(0.1)) { revealed = true } }
    }

    private static func figures(_ a: Activity) -> [(value: String, unit: String)] {
        var out: [(String, String)] = []
        if let d = a.distanceM, d > 0 { out.append(((d / 1000).formatted(.number.precision(.fractionLength(1))), "km")) }
        if let g = a.elevGainM, g > 0 { out.append((g.groupedInteger, "m D+")) }
        if let s = a.durationS, s > 0 {
            let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
            out.append((h > 0 ? "\(h) h \(m)" : "\(m) min", "tiempo"))
        }
        return out
    }

    private var title: String {
        if !outcome.isNew { return "Ya tenías esta actividad" }
        switch outcome.ascents.count {
        case 0: return "Actividad guardada"
        case 1: return "¡Nueva cumbre!"
        default: return "¡\(outcome.ascents.count) cumbres!"
        }
    }
}
