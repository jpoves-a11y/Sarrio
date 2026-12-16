import SwiftUI

/// Emblemas, como una vitrina: arriba cuántos tienes (una barra con un tramo por emblema, en su
/// metal) y el último; las Leyendas en su banda de obsidiana; lo que tienes «Muy cerca»; y cada
/// categoría en su estante plegable, con las medallas de pie sobre una balda y su placa debajo.
struct BadgesView: View {
    /// Dentro de Logros: sin título propio.
    var embedded = false
    @Environment(AchievementsStore.self) private var store
    @State private var selected: Badge?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if let catalog = store.catalog {
                    summary(catalog)
                        .padding(.bottom, Theme.Spacing.s)
                    if let legends = store.categories.first(where: { $0.name == "Leyendas" }) {
                        legendsBand(legends.badges)
                    }
                    if !store.closest.isEmpty {
                        closeShelf(Array(store.closest.prefix(3)))
                    }
                    ForEach(store.categories.filter { $0.name != "Leyendas" }, id: \.name) { category in
                        categoryShelf(category.name, category.badges)
                    }
                } else if let error = store.errorMessage {
                    EmptyStateView(icon: "medal", title: "No se han podido cargar", message: error, actionTitle: "Reintentar") {
                        Task { await store.loadBadges() }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, Theme.Spacing.xl)
                }
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationTitle(ifNotEmbedded: embedded ? nil : "Emblemas")
        .task { await store.loadBadges() }
        .refreshable { await store.loadBadges() }
        .sheet(item: $selected) { badge in
            BadgeDetailView(badge: badge)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: Partes

    /// «18 de 30 emblemas», la barra con un tramo por emblema (los conseguidos en su metal), los
    /// niveles con un punto de su color y el último que has conseguido.
    private func summary(_ catalog: BadgeCatalog) -> some View {
        let earned = store.earned
        let count = { (tiers: [BadgeTier]) in earned.filter { tiers.contains($0.tier) }.count }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(catalog.earned)").font(.heroValue).foregroundStyle(Theme.Colors.textPrimary)
                Text("de \(catalog.total) emblemas").font(.sarrio(17, .medium)).foregroundStyle(Theme.Colors.textSecondary)
            }
            BadgeSegments(badges: store.badges)
                .frame(height: 6)
                .padding(.vertical, 2)
            HStack(spacing: Theme.Spacing.m) {
                tierCount("bronce", count([.bronze]), .bronze)
                tierCount("plata", count([.silver]), .silver)
                tierCount("oro", count([.gold, .special]), .gold)
                if count([.legend]) > 0 { tierCount("leyenda", count([.legend]), .legend) }
            }
            if let last = earned.first, let date = last.earnedAt {
                Button { selected = last } label: {
                    HStack(spacing: 6) {
                        BadgeMedal(icon: last.icon, earned: true, size: 22)
                        Text("Último: \(last.name) · \(date.formatted(.dateTime.day().month(.abbreviated)))")
                            .font(.sarrio(13, .medium))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }

    private func tierCount(_ title: String, _ value: Int, _ tier: BadgeTier) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle().fill(tier.metal).frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text("\(value)").font(.sarrio(15, .semibold).monospacedDigit()).foregroundStyle(Theme.Colors.textPrimary)
            Text(title).font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Las Leyendas, en una banda de obsidiana: medallones en oro sobre una balda dorada, apagados
    /// hasta conseguirlos.
    private func legendsBand(_ badges: [Badge]) -> some View {
        let medal: CGFloat = 80
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("LEYENDAS")
                .font(.sarrio(12, .semibold))
                .tracking(2)
                .foregroundStyle(LegendColors.gold)
                .padding(.horizontal, Theme.Spacing.m)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    ForEach(badges) { badge in
                        Button { selected = badge } label: {
                            VStack(spacing: 6) {
                                BadgeMedal(icon: badge.icon, earned: true, size: medal, shine: badge.isEarned)
                                    .opacity(badge.isEarned ? 1 : 0.55)
                                    .legendAura(size: medal, intensity: badge.isEarned ? 1 : 0.35)
                                    .padding(.top, 10)
                                // El hueco de la balda
                                Color.clear.frame(height: Balda.thickness + 6)
                                Text(badge.name)
                                    .font(.sarrio(13, .semibold))
                                    .foregroundStyle(badge.isEarned ? .white : .white.opacity(0.7))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let text = badge.progressText {
                                    Text(text)
                                        .font(.sarrio(11, .medium).monospacedDigit())
                                        .foregroundStyle(LegendColors.gold)
                                        .minimumScaleFactor(0.7)
                                }
                            }
                            .frame(width: 100)
                        }
                        .buttonStyle(.pressableCard)
                    }
                }
                .background(alignment: .top) {
                    Balda(color: LegendColors.panel, edge: LegendColors.gold.opacity(0.55))
                        .padding(.top, 10 + medal)
                }
                .padding(.horizontal, Theme.Spacing.m)
            }
            .scrollClipDisabled()
        }
        .padding(.vertical, Theme.Spacing.l)
        .background(LegendColors.ink, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        // Filo dorado tenue: separa el bloque del fondo también en modo oscuro
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous).stroke(LegendColors.gold.opacity(0.28), lineWidth: 0.75))
        .elevation(.high)
    }

    /// Lo que tienes más cerca: los 3 emblemas con más progreso, con su anillo y lo que llevas.
    private func closeShelf(_ badges: [Badge]) -> some View {
        Shelf(id: "badges.close", title: "Muy cerca", summary: "Lo próximo que puedes conseguir") {
            BadgeShowcase(badges: badges, medal: 64, onSelect: { selected = $0 })
        }
    }

    /// Una categoría en su estante: «2 de 3» y, plegada, las miniaturas de las conseguidas.
    private func categoryShelf(_ name: String, _ badges: [Badge]) -> some View {
        let got = badges.filter(\.isEarned)
        return Shelf(id: "badges.\(name)", title: name, summary: "\(got.count) de \(badges.count)", peekWhenExpanded: false) {
            if !got.isEmpty {
                HStack(spacing: 4) {
                    ForEach(got.prefix(10)) { badge in BadgeMedal(icon: badge.icon, earned: true, size: 26) }
                }
                .padding(.top, 10)
            }
        } content: {
            BadgeShowcase(badges: badges, onSelect: { selected = $0 })
        }
    }
}

/// Una balda de la vitrina: las medallas de pie sobre un listón fino, cada una con su sombra de
/// contacto, y debajo, como placas, el nombre y la fecha (o lo que llevas). Con más de 4 medallas la
/// balda se desplaza. Toda la columna (medalla y placa) abre la ficha.
private struct BadgeShowcase: View {
    var badges: [Badge]
    var medal: CGFloat = 70
    var onSelect: (Badge) -> Void

    private static let top: CGFloat = 14
    private var scrolls: Bool { badges.count > 4 }

    var body: some View {
        if scrolls {
            ScrollView(.horizontal, showsIndicators: false) { shelf }
                .scrollClipDisabled()
        } else {
            shelf
        }
    }

    private var shelf: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(badges) { badge in
                Button { onSelect(badge) } label: { column(badge) }
                    .buttonStyle(.pressableCard)
                    .frame(width: scrolls ? 92 : nil)
                    .frame(maxWidth: scrolls ? nil : .infinity)
            }
        }
        .background(alignment: .top) {
            Balda().padding(.top, Self.top + medal)
        }
        .padding(.bottom, 4)
    }

    private func column(_ badge: Badge) -> some View {
        VStack(spacing: 0) {
            BadgeMedal(icon: badge.icon, earned: badge.isEarned, progress: badge.progress?.fraction, size: medal)
                .background(alignment: .bottom) {
                    // Sombra de contacto: la medalla apoyada en la balda
                    Ellipse()
                        .fill(.black.opacity(badge.isEarned ? 0.22 : 0.12))
                        .frame(width: medal * 0.6, height: 5)
                        .blur(radius: 2)
                        .offset(y: 3)
                }
                .padding(.top, Self.top)
            Color.clear.frame(height: Balda.thickness + 8)
            Text(badge.name)
                .font(.sarrio(13, .semibold))
                .foregroundStyle(badge.isEarned ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let earnedAt = badge.earnedAt {
                Text(earnedAt.formatted(.dateTime.day().month(.abbreviated).year()))
                    .font(.sarrio(11))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.top, 2)
            } else if let text = badge.progressText {
                Text(text)
                    .font(.sarrio(11, .medium).monospacedDigit())
                    .foregroundStyle(Theme.Colors.accent)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// El listón de una balda: fino, con un filo de luz arriba y una sombra suave debajo.
struct Balda: View {
    static let thickness: CGFloat = 6
    var color: Color = Theme.Colors.surface
    var edge: Color = .white.opacity(0.8)

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(color)
            .frame(height: Self.thickness)
            .overlay(alignment: .top) { Rectangle().fill(edge).frame(height: 0.75) }
            .overlay(RoundedRectangle(cornerRadius: 1.5, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 3)
            .accessibilityHidden(true)
    }
}

/// La barra del resumen: un tramo por emblema. Los conseguidos, primero y en el color de su metal;
/// los que faltan, en gris.
private struct BadgeSegments: View {
    var badges: [Badge]

    var body: some View {
        let earned = badges.filter(\.isEarned)
        let pending = badges.count - earned.count
        GeometryReader { geo in
            let count = max(1, badges.count)
            let gap: CGFloat = count > 40 ? 1 : 2
            let width = max(1, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(spacing: gap) {
                ForEach(earned) { badge in
                    Rectangle().fill(badge.tier.metal).frame(width: width)
                }
                ForEach(0..<pending, id: \.self) { _ in
                    Rectangle().fill(Theme.Colors.separator).frame(width: width)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("\(earned.count) de \(badges.count) emblemas")
    }
}

/// Ficha de un emblema: el medallón grande, que se inclina al dedo y brilla, con la condición,
/// la fecha y la actividad con que se ganó (o lo que falta).
struct BadgeDetailView: View {
    var badge: Badge
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.l) {
                    BadgeMedal(icon: badge.icon, earned: badge.isEarned || badge.tier == .legend,
                               progress: badge.progress?.fraction, size: 220, shine: badge.isEarned)
                        .opacity(badge.tier == .legend && !badge.isEarned ? 0.6 : 1)
                        .elevation(badge.isEarned ? .high : .low)
                        .motionSheen(enabled: badge.tier == .legend && badge.isEarned)
                        .interactiveTilt(maxAngle: 14)
                        .frame(width: 220, height: 220)
                        .background { if badge.tier == .legend { LegendAura(size: 220, intensity: badge.isEarned ? 1 : 0.4, onDark: false) } }
                        .padding(.top, Theme.Spacing.l)

                    VStack(spacing: Theme.Spacing.s) {
                        Text("\(badge.tier.title) · \(badge.category)".uppercased())
                            .font(.sarrio(12, .semibold))
                            .tracking(1.4)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        Text(badge.name)
                            .font(.sarrio(30, .bold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(badge.description)
                            .font(.sarrio(16))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, Theme.Spacing.m)

                    if let earnedAt = badge.earnedAt {
                        Card {
                            HStack {
                                Text("Conseguido").font(.sarrio(15)).foregroundStyle(Theme.Colors.textSecondary)
                                Spacer()
                                Text(earnedAt.formatted(.dateTime.day().month(.wide).year()))
                                    .font(.sarrio(15, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                            }
                        }
                        if let activity = library.activities.first(where: { $0.id == badge.activityId }) {
                            NavigationLink { ActivityDetailView(activity: activity) } label: {
                                MountainActivityRow(activity: activity)
                            }
                            .buttonStyle(.pressableCard)
                        }
                    } else if let progress = badge.progress, let text = badge.progressText {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Llevas").font(.sarrio(15)).foregroundStyle(Theme.Colors.textSecondary)
                                Spacer()
                                Text(text).font(.sarrio(17, .semibold).monospacedDigit()).foregroundStyle(Theme.Colors.textPrimary)
                            }
                            ProgressBar(fraction: progress.fraction)
                        }
                    } else {
                        Text("Aún no lo tienes")
                            .font(.sarrio(15, .medium))
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                .padding(Theme.Spacing.m)
            }
            .background(Theme.Colors.page)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } }
            }
        }
    }
}

/// Barra de progreso fina, del color de acento.
struct ProgressBar: View {
    var fraction: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.Colors.separator)
                Rectangle().fill(Theme.Colors.accent)
                    .frame(width: geo.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
        .animation(Theme.Motion.spring, value: fraction)
    }
}
