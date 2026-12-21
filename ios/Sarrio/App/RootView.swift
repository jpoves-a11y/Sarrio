import SwiftUI

struct RootView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        Group {
            switch session.state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                OnboardingView()
            case let .signedIn(me):
                // El usuario se elige una vez, antes de entrar
                if me.usernameLocked == false {
                    ChooseUsernameView()
                } else {
                    MainTabView()
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.state)
    }
}

struct MainTabView: View {
    @Environment(AchievementsStore.self) private var achievements
    @Environment(RouteNavigationSession.self) private var navigation
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(DeepLinks.self) private var deepLinks
    @Environment(SocialStore.self) private var social

    var body: some View {
        @Bindable var achievements = achievements
        @Bindable var navigation = navigation
        @Bindable var plannedRoutes = plannedRoutes
        @Bindable var deepLinks = deepLinks
        TabView(selection: $deepLinks.tab) {
            NavigationStack { LibraryView() }
                .tabItem { Label("Cumbres", systemImage: "mountain.2.fill") }
                .tag(AppTab.summits)
            NavigationStack { FeedView() }
                .tabItem { Label("Amigos", systemImage: "person.2.fill") }
                .tag(AppTab.friends)
                // Novedades: avisos sin leer y lo nuevo de mis amigos
                .badge(social.badgeTotal)
            // El globo, en el centro
            NavigationStack { GlobeView() }
                .tabItem { Label("Globo", systemImage: "globe.europe.africa.fill") }
                .tag(AppTab.globe)
            NavigationStack { AchievementsView() }
                .tabItem { Label("Logros", systemImage: "medal") }
                .tag(AppTab.achievements)
            NavigationStack { ProfileView() }
                .tabItem { Label("Perfil", systemImage: "person.crop.circle") }
                .tag(AppTab.profile)
        }
        .task {
            // Permiso de notificaciones (una vez) y las novedades al entrar
            await Push.setUp()
            await social.refreshBadge()
        }
        // Emblemas nuevos de cualquier subida (importación, Apple Health, Polar): uno detrás de otro
        .fullScreenCover(isPresented: $achievements.isCelebrating) {
            BadgeCelebrationSequence()
        }
        // Siguiendo una ruta por hacer (se puede minimizar: sigue en segundo plano)
        .fullScreenCover(isPresented: $navigation.isPresented) {
            RouteNavigationView()
        }
        // Diseñar o editar una ruta (desde Cumbres, el perfil, la ficha de un pico o «Añadir rutas»)
        .fullScreenCover(item: $plannedRoutes.plannerRequest) { request in
            RouteDesignerView(request: request)
        }
        // Una salida grabada que quedó sin guardar (iOS cerró la app a mitad)
        .sheet(item: Binding(
            get: { navigation.isActive ? nil : navigation.pendingRecovery },
            set: { navigation.pendingRecovery = $0 }
        )) { recording in
            RecordingSummaryView(recording: recording) { navigation.close() }
                .interactiveDismissDisabled()
        }
        // Invitación de un amigo (sarrio://u/<usuario>)
        .sheet(item: $deepLinks.profile) { link in
            NavigationStack { UserProfileView(username: link.username) }
        }
        // El QR de la web de Sarrio, escaneado con la cámara (sarrio://ordenador?code=…)
        .sheet(item: $deepLinks.computerLogin) { link in
            NavigationStack {
                ConnectComputerView(initialCode: link.code.isEmpty ? nil : link.code) { deepLinks.computerLogin = nil }
            }
            .presentationCornerRadius(Theme.Radius.hero)
        }
    }
}
