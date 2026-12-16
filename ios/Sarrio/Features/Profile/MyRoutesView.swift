import SarrioKit
import SwiftUI

/// Perfil › Mis rutas: todas las rutas guardadas, las diseñadas y las importadas. Solo las ves tú.
struct MyRoutesView: View {
    @Environment(PlannedRoutesStore.self) private var routes
    @Environment(LibraryStore.self) private var library

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Theme.Spacing.s) {
                ForEach(Array(routes.routes.enumerated()), id: \.element.id) { index, route in
                    NavigationLink { PlannedRouteDetailView(route: route) } label: {
                        PlannedRouteCard(route: route, climbed: climbed, downloaded: isDownloaded(route))
                    }
                    .buttonStyle(.pressableCard)
                    .scrollDepth()
                    .staggeredAppear(index)
                }
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .navigationTitle("Mis rutas")
        .toolbar {
            Button { routes.plannerRequest = .init() } label: {
                Image(systemName: "plus").fontWeight(.semibold)
            }
            .accessibilityLabel("Diseñar una ruta")
        }
        .refreshable { await routes.load() }
    }

    private var climbed: Set<Int64> { Set((library.library?.ascents ?? []).map(\.peak.id)) }

    private func isDownloaded(_ route: PlannedRoute) -> Bool {
        if case .ready? = routes.offline[route.id] { return true }
        return false
    }
}
