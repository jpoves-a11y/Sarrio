import Combine
import SarrioKit
import SwiftUI

/// Tu perfil. Arriba, quién eres: tu techo en 3D, tu foto, tu nombre, tus amigos y tus cifras. Debajo,
/// cada sección en su bloque: Emblemas (una vitrina), Salidas y Mis rutas. Los ajustes, en el engranaje.
struct ProfileView: View {
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @Environment(AchievementsStore.self) private var achievements
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(SocialStore.self) private var social
    @Environment(DeepLinks.self) private var deepLinks
    @State private var editing = false
    /// La portada ya no se ve: el nombre pasa a la barra.
    @State private var scrolled = false
    @State private var choosingCover = false
    @State private var hasCustomCover = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let me = session.me {
                    ProfileCover(peak: highestPeak, userId: me.id) { id in
                        deepLinks.globePeakId = id
                        deepLinks.tab = .globe
                    }
                    // Mantener pulsada: otra portada
                    .contextMenu {
                        Button { choosingCover = true } label: { Label("Elegir de la galería", systemImage: "photo.on.rectangle") }
                        if hasCustomCover {
                            Button { ProfileCoverStore.remove(for: me.id) } label: { Label("Volver a mi techo en 3D", systemImage: "mountain.2") }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        // Con foto propia no hay rótulo: el botón va en su sitio
                        Button { choosingCover = true } label: {
                            Image(systemName: "camera")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 0.5))
                        }
                        .padding(.trailing, Theme.Spacing.m)
                        .padding(.bottom, hasCustomCover ? 14 : 62)
                        .accessibilityLabel("Cambiar la portada")
                    }
                    .onGeometryChange(for: Bool.self) { proxy in
                        proxy.frame(in: .named(ProfileCover.space)).maxY < 110
                    } action: { hidden in
                        withAnimation(Theme.Motion.snappy) { scrolled = hidden }
                    }
                    identity(me)
                        .padding(.horizontal, Theme.Spacing.m)
                    ProfileFigures()
                        .padding(.horizontal, Theme.Spacing.m)
                        .padding(.top, Theme.Spacing.l)
                }
                VStack(spacing: 14) {
                    badgesBlock
                    activitiesBlock
                    routesBlock
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.top, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
        .coordinateSpace(name: ProfileCover.space)
        .ignoresSafeArea(.container, edges: .top)
        // Sin el difuminado de iOS 26 bajo la barra: cortaba la portada por arriba
        .modifier(NoTopScrollEdgeEffect())
        .background(Theme.Colors.page)
        .navigationTitle("Perfil")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(session.me?.displayName ?? "Perfil")
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .opacity(scrolled ? 1 : 0)
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsView() } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(scrolled ? Theme.Colors.accent : .white)
                        .shadow(color: .black.opacity(scrolled ? 0 : 0.35), radius: 3, y: 1)
                }
                .accessibilityLabel("Ajustes")
            }
        }
        .task { if library.library == nil { await library.load() } }
        .task { await achievements.loadBadges() }
        .task { if social.friends == nil { await social.refreshFriends() } }
        .task { if plannedRoutes.routes.isEmpty { await plannedRoutes.load() } }
        .coverPhotoPicker(isPresented: $choosingCover, userId: session.me?.id)
        .onAppear { hasCustomCover = ProfileCoverStore.hasCustom(session.me?.id) }
        .onReceive(NotificationCenter.default.publisher(for: .sarrioProfileCoverChanged)) { _ in
            hasCustomCover = ProfileCoverStore.hasCustom(session.me?.id)
        }
        .sheet(isPresented: $editing) {
            if let me = session.me { NavigationStack { EditProfileView(me: me) } }
        }
    }

    /// Tu cima más alta.
    private var highestPeak: PeakRef? {
        library.peakGroups.max { ($0.peak.ele ?? 0) < ($1.peak.ele ?? 0) }?.peak
    }

    // MARK: Quién eres

    private func identity(_ me: Me) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                AvatarView(name: me.displayName, userId: me.id, avatarKey: me.avatarKey, size: 88)
                    .background(Circle().fill(Theme.Colors.page))
                    .overlay(Circle().stroke(Theme.Colors.page, lineWidth: 3))
                    .elevation(.medium)
                Spacer(minLength: Theme.Spacing.s)
                Button { editing = true } label: {
                    Text("Editar perfil")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .stroke(Theme.Colors.textPrimary.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            }
            // La foto monta sobre la portada
            .padding(.top, -44)

            Text(me.displayName)
                .font(.sarrio(26, .bold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.Spacing.s)
            Text(me.city.map { "@\(me.username) · \($0)" } ?? "@\(me.username)")
                .font(.sarrio(15))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if let bio = me.bio, !bio.isEmpty {
                Text(bio)
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.Spacing.s)
            }
            friendsRow.padding(.top, 12)
        }
    }

    /// «23 amigos», con sus caras y las solicitudes pendientes.
    private var friendsRow: some View {
        let friends = social.friends?.friends ?? []
        let requests = social.friends?.incoming.count ?? 0
        return NavigationLink { FriendsView() } label: {
            HStack(spacing: 10) {
                if !friends.isEmpty {
                    HStack(spacing: -8) {
                        ForEach(friends.prefix(3)) { person in
                            AvatarView(name: person.displayName, userId: person.id, avatarKey: person.avatarKey, size: 26)
                                .overlay(Circle().stroke(Theme.Colors.page, lineWidth: 2))
                        }
                    }
                }
                if friends.isEmpty {
                    Text("Busca a tus amigos").font(.sarrio(15, .semibold)).foregroundStyle(Theme.Colors.accent)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(friends.count)").font(.sarrio(15, .bold)).foregroundStyle(Theme.Colors.textPrimary)
                        Text(friends.count == 1 ? "amigo" : "amigos").font(.sarrio(15)).foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                if requests > 0 {
                    Text(requests == 1 ? "1 solicitud" : "\(requests) solicitudes")
                        .font(.sarrio(12, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Emblemas

    /// Los cuatro mejores de pie en su balda (Leyendas, oro, especiales, plata, bronce; los más
    /// recientes antes). Sin ninguno aún, los más cercanos en gris. Todo el bloque abre Emblemas.
    private var badgesBlock: some View {
        let catalog = achievements.catalog
        let rank: [BadgeTier: Int] = [.legend: 0, .gold: 1, .special: 2, .silver: 3, .bronze: 4]
        let best = achievements.earned.sorted {
            let a = rank[$0.tier] ?? 9, b = rank[$1.tier] ?? 9
            return a != b ? a < b : ($0.earnedAt ?? .distantPast) > ($1.earnedAt ?? .distantPast)
        }
        let shown = best.isEmpty ? Array(achievements.closest.prefix(4)) : Array(best.prefix(4))
        return NavigationLink { BadgesView() } label: {
            Block(title: "Emblemas", summary: best.isEmpty && !shown.isEmpty ? "Te falta poco" : nil) {
                if let catalog {
                    HStack(spacing: 3) {
                        Text("\(catalog.earned) de \(catalog.total)").font(.sarrio(13, .medium).monospacedDigit())
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.Colors.textSecondary)
                }
            } content: {
                if let catalog {
                    ProgressBar(fraction: Double(catalog.earned) / Double(max(catalog.total, 1)), height: 2)
                        .padding(.top, 12)
                }
                if shown.isEmpty {
                    Text("Sube tu primera cima y conseguirás tu primer emblema.")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                } else {
                    showcase(shown)
                }
            }
        }
        .buttonStyle(.pressableCard)
    }

    private func showcase(_ badges: [Badge]) -> some View {
        let medal: CGFloat = 60
        return ZStack(alignment: .top) {
            Balda().padding(.top, medal + 2).padding(.horizontal, -4)
            HStack(alignment: .top, spacing: 4) {
                ForEach(badges) { badge in
                    VStack(spacing: 0) {
                        BadgeMedal(icon: badge.icon, earned: badge.isEarned || badge.tier == .legend,
                                   progress: badge.isEarned ? nil : badge.progress?.fraction, size: medal, shine: badge.tier == .legend)
                            .opacity(badge.isEarned || badge.tier != .legend ? 1 : 0.55)
                            .elevation(badge.isEarned ? .medium : .low)
                            .frame(height: medal + 2, alignment: .bottom)
                        Text(badge.name)
                            .font(.sarrio(12, .semibold))
                            .foregroundStyle(badge.isEarned ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, Balda.thickness + 9)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 16)
    }

    // MARK: Salidas

    private var activitiesBlock: some View {
        let mountain = library.activities.filter { $0.sport.isMountain }
        let summary = mountain.first.map { "La última, \($0.startAt.formatted(.relative(presentation: .named)))" }
        return Block(title: "Salidas", summary: summary) {
            NavigationLink { MountainActivitiesView() } label: {
                Text("Ver todas").font(.sarrio(14, .semibold)).foregroundStyle(Theme.Colors.accent)
            }
        } content: {
            if mountain.isEmpty {
                Text("Aún no hay salidas.")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.top, Theme.Spacing.s)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(mountain.prefix(3).enumerated()), id: \.element.id) { index, activity in
                        NavigationLink { ActivityDetailView(activity: activity) } label: {
                            OutingRow(activity: activity, last: index == min(2, mountain.count - 1))
                        }
                        .buttonStyle(.pressableCard)
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    // MARK: Mis rutas

    /// Descargada para usarla sin conexión.
    private func isOffline(_ route: PlannedRoute) -> Bool {
        if case .ready = plannedRoutes.offline[route.id] { return true }
        return false
    }

    /// Las rutas guardadas (diseñadas en Sarrio o importadas). Solo las ves tú.
    private var routesBlock: some View {
        let routes = plannedRoutes.routes
        let offline = routes.filter(isOffline).count
        var summary: String?
        if !routes.isEmpty {
            summary = routes.count == 1 ? "1 ruta" : "\(routes.count) rutas"
            if offline > 0 { summary! += " · \(offline) sin conexión" }
        }
        return Block(title: "Mis rutas", summary: summary) {
            if !routes.isEmpty {
                NavigationLink { MyRoutesView() } label: {
                    Text("Ver todas").font(.sarrio(14, .semibold)).foregroundStyle(Theme.Colors.accent)
                }
            }
        } content: {
            VStack(spacing: 0) {
                if routes.isEmpty {
                    Text("Aún no tienes rutas.")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Theme.Spacing.s)
                } else {
                    ForEach(routes.prefix(3)) { route in
                        NavigationLink { PlannedRouteDetailView(route: route) } label: {
                            RouteRow(route: route, downloaded: isOffline(route))
                        }
                        .buttonStyle(.pressableCard)
                    }
                }
                Button { plannedRoutes.plannerRequest = .init() } label: {
                    HStack(spacing: 8) {
                        RouteDesignIcon()
                            .frame(width: 22, height: 22)
                            .foregroundStyle(Theme.Colors.accent)
                        Text("Diseñar una ruta")
                            .font(.sarrio(15, .semibold))
                            .foregroundStyle(Theme.Colors.accent)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)
        }
    }
}

/// Quita el difuminado que iOS 26 pone arriba al desplazar (la portada va a sangre).
private struct NoTopScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

// MARK: - Filas

/// Una salida en una línea: el día, su nombre, sus cifras y cuántas cimas.
private struct OutingRow: View {
    var activity: Activity
    var last: Bool

    private static let months = ["ENE", "FEB", "MAR", "ABR", "MAY", "JUN", "JUL", "AGO", "SEP", "OCT", "NOV", "DIC"]

    var body: some View {
        let calendar = Calendar.current
        let summits = activity.ascents?.count ?? 0
        HStack(spacing: 12) {
            VStack(spacing: 1) {
                Text("\(calendar.component(.day, from: activity.startAt))")
                    .font(.sarrio(20, .semibold).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(Self.months[calendar.component(.month, from: activity.startAt) - 1])
                    .font(.sarrio(10, .semibold))
                    .tracking(1)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .frame(width: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.displayTitle)
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(figures)
                    .font(.sarrio(13).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            if summits > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "mountain.2.fill").font(.system(size: 11, weight: .semibold))
                    Text("\(summits)").font(.sarrio(13, .semibold).monospacedDigit())
                }
                .foregroundStyle(Theme.Colors.accent)
                .accessibilityLabel(summits == 1 ? "1 cima" : "\(summits) cimas")
            } else {
                Text("Sin cimas").font(.sarrio(12, .medium)).foregroundStyle(Theme.Colors.textSecondary.opacity(0.8))
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
        }
    }

    /// «12,8 km · 1.020 m+ · 4 h 50».
    private var figures: String {
        var parts: [String] = []
        if let d = activity.distanceM, d > 0 { parts.append(RouteFormat.distance(d)) }
        if let g = activity.elevGainM, g > 0 { parts.append("\(g.groupedInteger) m+") }
        if let s = activity.durationS, s > 0 {
            let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
            parts.append(h > 0 ? "\(h) h \(String(format: "%02d", m))" : "\(m) min")
        }
        return parts.joined(separator: " · ")
    }
}

/// Una ruta guardada en una línea: diseñada o importada, su nombre, sus cifras y si está sin conexión.
private struct RouteRow: View {
    var route: PlannedRoute
    var downloaded: Bool

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if route.isDesigned {
                    RouteDesignIcon()
                } else {
                    Image(systemName: "doc.text").font(.system(size: 20, weight: .light))
                }
            }
            .foregroundStyle(Theme.Colors.accent)
            .frame(width: 30, height: 30)
            .frame(width: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(route.displayTitle)
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(figures)
                    .font(.sarrio(13).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            if downloaded {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Theme.Colors.accent)
                    .accessibilityLabel("Sin conexión")
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
    }

    /// «8 h 30 min · 17,2 km · 1.520 m+».
    private var figures: String {
        var parts = [route.estimatedDuration.hoursAndMinutes]
        if let d = route.distanceM { parts.append(RouteFormat.distance(d)) }
        if let g = route.elevGainM { parts.append("\(g.groupedInteger) m+") }
        return parts.joined(separator: " · ")
    }
}
