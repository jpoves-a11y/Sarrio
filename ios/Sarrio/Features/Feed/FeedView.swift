import CoreLocation
import SwiftUI

/// Pestaña Amigos: lo que hacéis tú y tus amigos (salidas, cimas, emblemas y retos), con likes
/// y comentarios. Arriba, los avisos y añadir amigos.
struct FeedView: View {
    @Environment(SocialStore.self) private var social
    @Environment(DeepLinks.self) private var deepLinks
    @State private var showNotifications = false
    @State private var showFriends = false
    @State private var commentsFor: FeedItem?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if social.items.isEmpty {
                    if !social.loadedOnce {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Theme.Spacing.xl)
                    } else if let error = social.errorMessage {
                        EmptyStateView(icon: "person.2", title: "No se ha podido cargar", message: error, actionTitle: "Reintentar") {
                            Task { await social.refresh() }
                        }
                    } else {
                        EmptyStateView(icon: "person.2", title: "Tu cordada",
                                       message: "Añade amigos para ver sus cimas, emblemas y retos.",
                                       actionTitle: "Añadir amigos") { showFriends = true }
                    }
                } else {
                    if social.friends?.incoming.isEmpty == false { requestsBanner }
                    MonthLeaderboard()
                    ForEach(Array(social.items.enumerated()), id: \.element.id) { index, item in
                        FeedCard(item: item) { commentsFor = item }
                            .staggeredAppear(min(index, 6))
                            .onAppear { if item.id == social.items.last?.id { Task { await social.loadMore() } } }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationTitle("Amigos")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showFriends = true } label: {
                    Image(systemName: "person.badge.plus").font(.system(size: 16, weight: .regular))
                }
                .accessibilityLabel("Añadir amigos")
                Button { showNotifications = true } label: {
                    Image(systemName: "bell").font(.system(size: 16, weight: .regular))
                        .overlay(alignment: .topTrailing) {
                            if social.unread > 0 {
                                Text("\(min(social.unread, 9))")
                                    .font(.sarrio(10, .bold))
                                    .foregroundStyle(.white)
                                    .frame(minWidth: 15, minHeight: 15)
                                    .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                    .offset(x: 8, y: -7)
                            }
                        }
                }
                .accessibilityLabel(social.unread > 0 ? "Avisos, \(social.unread) sin leer" : "Avisos")
            }
        }
        .task {
            await social.refresh()
            await social.markFeedSeen()
        }
        .refreshable {
            await social.refresh()
            await social.markFeedSeen()
        }
        .navigationDestination(isPresented: $showNotifications) { NotificationsView() }
        .navigationDestination(isPresented: $showFriends) { FriendsView() }
        // Al tocar una notificación de solicitud
        .onChange(of: deepLinks.showFriends, initial: true) { _, open in
            guard open else { return }
            showFriends = true
            deepLinks.showFriends = false
        }
        .sheet(item: $commentsFor) { item in
            CommentsSheet(item: item)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Solicitudes pendientes, discretas arriba del todo.
    private var requestsBanner: some View {
        let count = social.friends?.incoming.count ?? 0
        return Button { showFriends = true } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Theme.Colors.accent)
                Text(count == 1 ? "1 solicitud de amistad" : "\(count) solicitudes de amistad")
                    .font(.sarrio(15, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13)).foregroundStyle(Theme.Colors.textSecondary)
            }
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressableCard)
    }
}

/// Un elemento del feed: quién, qué y cuándo; likes y comentarios abajo.
struct FeedCard: View {
    var item: FeedItem
    var onComments: () -> Void
    @Environment(SocialStore.self) private var social
    @Environment(SessionStore.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header
            content
            if let achievements = item.achievements, !achievements.isEmpty {
                AchievementShelf(items: achievements)
            }
            actions
        }
        .padding(.vertical, Theme.Spacing.m)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
    }

    private var isMine: Bool { item.actor.id == session.me?.id }

    private var header: some View {
        NavigationLink {
            UserProfileView(username: item.actor.username)
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                AvatarView(name: item.actor.displayName, userId: item.actor.id, avatarKey: item.actor.avatarKey, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isMine ? "Tú" : item.actor.displayName)
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.at.formatted(.relative(presentation: .named)))
                        .font(.sarrio(12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isMine)
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .activity, .ascent:
            outing
        case .badge:
            if let badge = item.badge {
                achievement(icon: badge.icon, legend: badge.tier == .legend, verb: "ha conseguido", title: badge.name, subtitle: badge.description)
            }
        case .challengeCompleted:
            if let challenge = item.challenge {
                achievement(icon: challenge.medalIcon, legend: challenge.badgeId != nil, verb: "ha completado", title: challenge.title, subtitle: nil)
            }
        case .unknown:
            EmptyView()
        }
    }

    /// Salida o cima: las cimas con su altitud y las cifras de la actividad. Abre el detalle.
    @ViewBuilder private var outing: some View {
        let peaks = item.ascents ?? []
        let card = VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let camera = RouteCamera(item.route), let activity = item.activity {
                // Imagen estática en 3D con el recorrido entero resaltado y las banderillas
                FeedRouteSnapshot(activityId: activity.id, segments: camera.segments, peaks: peaks.map(\.peak))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .elevation(.medium)
                    .padding(.bottom, Theme.Spacing.xs)
            }
            if peaks.isEmpty, let activity = item.activity {
                HStack(spacing: Theme.Spacing.s) {
                    SportBadge(sport: activity.sport, size: 30)
                    Text(activity.displayTitle)
                        .font(.sarrio(20, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(peaks) { ascent in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.Colors.accent)
                    Text(ascent.peak.displayName)
                        .font(.sarrio(20, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Spacing.s)
                    if let ele = ascent.peak.ele {
                        Text("\(ele.groupedInteger) m")
                            .font(.sarrio(17, .semibold).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                }
            }
            if let activity = item.activity { stats(activity) }
        }
        .contentShape(Rectangle())
        if let activity = item.activity {
            NavigationLink { ActivityDetailView(activity: activity) } label: { card }
                .buttonStyle(.pressableCard)
        } else {
            card
        }
    }

    private func stats(_ a: Activity) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            if let d = a.distanceM, d > 0 { stat((d / 1000).formatted(.number.precision(.fractionLength(1))), "km") }
            if let g = a.elevGainM, g > 0 { stat(g.groupedInteger, "m D+") }
            if let s = a.durationS, s > 0 {
                let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
                stat(h > 0 ? "\(h) h \(m)" : "\(m)", h > 0 ? "min" : "min")
            }
        }
        .padding(.top, 2)
    }

    private func stat(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.sarrio(15, .semibold).monospacedDigit()).foregroundStyle(Theme.Colors.textPrimary)
            Text(unit).font(.sarrio(12)).foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    private func achievement(icon: String, legend: Bool, verb: String, title: String, subtitle: String?) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            BadgeMedal(icon: icon, earned: true, size: 64, shine: legend)
                .elevation(.medium)
                .background { if legend { LegendAura(size: 64, onDark: false) } }
                .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text(verb.uppercased())
                    .font(.sarrio(11, .semibold))
                    .tracking(1.2)
                    .foregroundStyle(legend ? LegendColors.gold : Theme.Colors.textSecondary)
                Text(title)
                    .font(.sarrio(19, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.sarrio(13))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Theme.Spacing.l) {
            Button {
                Task { await social.toggleLike(item) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: item.likedByMe ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(item.likedByMe ? Theme.Colors.accent : Theme.Colors.textSecondary)
                        .scaleEffect(item.likedByMe ? 1.12 : 1)
                        .animation(.spring(response: 0.3, dampingFraction: 0.45), value: item.likedByMe)
                    if item.likeCount > 0 {
                        Text("\(item.likeCount)").font(.sarrio(14, .medium).monospacedDigit()).foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: item.likedByMe)
            .accessibilityLabel(item.likedByMe ? "Quitar me gusta" : "Me gusta")

            Button(action: onComments) {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    if item.commentCount > 0 {
                        Text("\(item.commentCount)").font(.sarrio(14, .medium).monospacedDigit()).foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Comentarios")
            Spacer()
        }
    }
}

/// Encuadre de la ruta para el mapa del feed: centro de su caja y una distancia de cámara que la
/// deja entera a la vista (con aire), entre 1,5 y 30 km.
struct RouteCamera {
    var center: CLLocationCoordinate2D
    var distance: CLLocationDistance
    var segments: [[CLLocationCoordinate2D]]

    init?(_ route: [[[Double]]]?) {
        let segments = (route ?? []).map { seg in
            seg.compactMap { p in p.count >= 2 ? CLLocationCoordinate2D(latitude: p[0], longitude: p[1]) : nil }
        }.filter { $0.count >= 2 }
        let all = segments.flatMap { $0 }
        guard let first = all.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for c in all {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let midLat = (minLat + maxLat) / 2
        let spanNS = (maxLat - minLat) * 111_000
        let spanEW = (maxLon - minLon) * 111_000 * cos(midLat * .pi / 180)
        self.center = CLLocationCoordinate2D(latitude: midLat, longitude: (minLon + maxLon) / 2)
        self.distance = min(30_000, max(1_500, max(spanNS, spanEW) * 1.9))
        self.segments = segments
    }
}


// MARK: - Estante de logros

/// Emblemas y retos conseguidos con la salida, en un estante que se desliza en horizontal; cada
/// medalla abre su ficha.
struct AchievementShelf: View {
    var items: [FeedItem]
    @State private var selected: FeedItem?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(items.count == 1 ? "CONSEGUIDO EN ESTA SALIDA" : "\(items.count) LOGROS EN ESTA SALIDA")
                .font(.sarrio(11, .semibold))
                .tracking(1.2)
                .foregroundStyle(Theme.Colors.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button { selected = item } label: { tile(item) }
                            .buttonStyle(.pressableCard)
                            .staggeredAppear(index)
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
                .padding(.horizontal, 2)
            }
            .scrollClipDisabled()
        }
        .sheet(item: $selected) { item in
            FeedAchievementSheet(item: item)
                .presentationDetents([.medium, .large])
        }
    }

    private func tile(_ item: FeedItem) -> some View {
        let info = Self.info(item)
        return VStack(spacing: 6) {
            BadgeMedal(icon: info.icon, earned: true, size: 64, shine: info.legend)
                .elevation(.medium)
                .background { if info.legend { LegendAura(size: 64, onDark: false) } }
                .frame(width: 72, height: 72)
            // La balda sobre la que se apoya la medalla: un filo con sombra
            Rectangle()
                .fill(Theme.Colors.separator)
                .frame(width: 84, height: 2)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
            Text(info.title)
                .font(.sarrio(12, .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 92)
            Text(info.kind)
                .font(.sarrio(10, .medium))
                .foregroundStyle(info.legend ? LegendColors.gold : Theme.Colors.textSecondary)
        }
        .frame(width: 96)
        .contentShape(Rectangle())
    }

    static func info(_ item: FeedItem) -> (icon: String, title: String, kind: String, legend: Bool, subtitle: String?) {
        if let badge = item.badge {
            return (badge.icon, badge.name, badge.tier == .legend ? "Leyenda" : "Emblema", badge.tier == .legend, badge.description)
        }
        if let challenge = item.challenge {
            return (challenge.medalIcon, challenge.title, "Reto", challenge.badgeId != nil, nil)
        }
        return ("challenge-generic-summits", "", "", false, nil)
    }
}

/// La ficha de un logro del estante: la medalla grande, qué es y, si es un reto, su detalle.
private struct FeedAchievementSheet: View {
    var item: FeedItem
    @Environment(\.apiClient) private var api
    @State private var challenge: Challenge?

    var body: some View {
        let info = AchievementShelf.info(item)
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.m) {
                    BadgeMedal(icon: info.icon, earned: true, size: 180, shine: info.legend)
                        .elevation(.high)
                        .motionSheen(enabled: info.legend)
                        .interactiveTilt(maxAngle: 14)
                        .background { if info.legend { LegendAura(size: 180, onDark: false) } }
                        .frame(width: 190, height: 190)
                        .padding(.top, Theme.Spacing.l)
                    Text((item.badge != nil ? "\(item.actor.displayName) ha conseguido" : "\(item.actor.displayName) ha completado").uppercased())
                        .font(.sarrio(11, .semibold))
                        .tracking(1.2)
                        .foregroundStyle(info.legend ? LegendColors.gold : Theme.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                    Text(info.title)
                        .font(.sarrio(26, .bold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = info.subtitle {
                        Text(subtitle)
                            .font(.sarrio(15))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let challenge {
                        NavigationLink { ChallengeDetailView(challenge: challenge) } label: {
                            Text("Ver el reto")
                        }
                        .buttonStyle(.primary)
                        .padding(.top, Theme.Spacing.s)
                    }
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.page)
        }
        .task {
            guard let id = item.challenge?.id else { return }
            challenge = try? await api.challenge(id: id).challenge
        }
    }
}
