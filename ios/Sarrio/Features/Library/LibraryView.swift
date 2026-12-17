import SarrioKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let gpx = UTType(importedAs: "com.topografix.gpx")
    static let fit = UTType(importedAs: "com.garmin.fit")
    static let tcx = UTType(importedAs: "com.garmin.tcx")
}

/// Biblioteca de cumbres: la cima más alta en 3D, los picos subidos y las actividades recientes.
struct LibraryView: View {
    /// «Hechas | Por hacer» (no confundir con `Shelf`, los estantes de cumbres).
    enum Collection: String, CaseIterable, Identifiable {
        case done, planned
        var id: String { rawValue }
        var title: String { self == .done ? "Hechas" : "Por hacer" }
    }

    @Environment(LibraryStore.self) private var store
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(RouteNavigationSession.self) private var navigation
    @State private var addingRoutes = false
    @State private var collection: Collection = .done

    var body: some View {
        @Bindable var store = store
        ScrollView {
            LazyVStack(spacing: Theme.Spacing.l) {
                if navigation.isActive, !navigation.isPresented {
                    NavigationBanner().transition(.move(edge: .top).combined(with: .opacity))
                }
                if let progress = store.syncProgress {
                    SyncStatusCard(progress: progress)
                        .padding(.top, Theme.Spacing.s)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Picker("Rutas", selection: $collection.animation(Theme.Motion.spring)) {
                    ForEach(Collection.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.top, Theme.Spacing.s)
                .sensoryFeedback(.selection, trigger: collection)
                if collection == .planned {
                    PlannedRoutesSection { addingRoutes = true }
                } else if let library = store.library, !library.ascents.isEmpty {
                    if let highest = library.summary.highestPeak {
                        SummitHero(peak: highest, summary: library.summary, elevationGain: store.totalElevationGain)
                            .staggeredAppear(0)
                    }
                    if !store.healthConnected && HealthKitService.isAvailable {
                        HealthConnectCard { Task { await store.connectHealth() } }.staggeredAppear(1)
                    }
                    if store.polarAvailable && !store.polarConnected {
                        PolarConnectCard { Task { await store.connectPolar() } }.staggeredAppear(1)
                    }
                    peaksSection.staggeredAppear(2)
                    if !summitedActivities.isEmpty { activitiesSection.staggeredAppear(3) }
                } else if store.isLoading && store.library == nil {
                    ProgressView().padding(.top, 120)
                } else {
                    emptyState
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.xl)
        }
        .background(Theme.Colors.page)
        .navigationTitle("Cumbres")
        .safeAreaInset(edge: .bottom) {
            // Las sincronizaciones tienen su tarjeta de progreso arriba; la píldora queda para los archivos
            if store.isImporting || plannedRoutes.isSaving {
                ProgressPill(text: plannedRoutes.isSaving ? "Guardando la ruta…" : "Buscando cumbres…")
                    .padding(.bottom, Theme.Spacing.s)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.spring, value: store.isImporting || plannedRoutes.isSaving)
        .toolbar {
            Button { addingRoutes = true } label: {
                Image(systemName: "plus").fontWeight(.semibold)
            }
            .accessibilityLabel("Añadir rutas")
        }
        .sheet(isPresented: $addingRoutes) {
            AddRoutesView()
                .presentationDetents([.large])
                .presentationCornerRadius(Theme.Radius.hero)
        }
        .sheet(item: $store.pendingImport) { pending in
            ImportIntentSheet(pending: pending) { planned in
                Task { await store.resolve(pending, planned: planned) }
            }
            .presentationDetents([.medium, .large])
            .presentationCornerRadius(Theme.Radius.hero)
        }
        // Una ruta recién guardada: su ficha, en «Por hacer»
        .navigationDestination(item: Binding(get: { plannedRoutes.justSaved }, set: { plannedRoutes.justSaved = $0 })) { route in
            PlannedRouteDetailView(route: route)
        }
        .onChange(of: plannedRoutes.justSaved) { _, saved in
            if saved != nil { collection = .planned }
        }
        .alert("Algo no ha ido bien", isPresented: Binding(
            get: { plannedRoutes.errorMessage != nil },
            set: { if !$0 { plannedRoutes.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(plannedRoutes.errorMessage ?? "")
        }
        .sheet(item: $store.lastImport) { outcome in
            ImportResultView(outcome: outcome)
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(Theme.Radius.hero)
        }
        .alert("Algo no ha ido bien", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .task { await store.load() }
        .refreshable { await store.load() }
    }

    // MARK: Secciones

    /// «Tus picos» en estantes (por cordillera, altitud o año), cada uno con su silueta y plegable.
    /// El primero sale desplegado; luego se recuerda cómo los dejas.
    private var peaksSection: some View {
        @Bindable var store = store
        return VStack(spacing: Theme.Spacing.s + 2) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: "Tus picos")
                Menu {
                    Section("Agrupar por") {
                        Picker("Agrupar por", selection: $store.grouping) {
                            ForEach(PeakShelves.Grouping.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                    Section("Ordenar") {
                        Picker("Ordenar", selection: $store.shelfOrder) {
                            ForEach(PeakShelves.Order.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Label(store.grouping.title, systemImage: "square.stack.3d.up")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .accessibilityLabel("Agrupar y ordenar tus picos")
            }
            ForEach(Array(store.peakShelves.enumerated()), id: \.element.shelf.id) { index, entry in
                // Por cordillera, su perfil real; agrupados de otra forma (o «Otras zonas»), la estándar
                PeakShelfView(shelf: entry.shelf, rows: entry.rows, defaultExpanded: index == 0,
                              realProfile: store.grouping == .range && entry.shelf.title != PeakShelves.otherRanges)
            }
        }
        .animation(Theme.Motion.spring, value: store.grouping)
        .animation(Theme.Motion.spring, value: store.shelfOrder)
    }

    /// En Cumbres, solo las actividades en las que coronaste alguna cima (todas están en Perfil).
    private var summitedActivities: [Activity] { store.activities.filter { !($0.ascents ?? []).isEmpty } }

    /// Las últimas salidas con cima, en su estante (plegado de entrada: lo primero son los picos).
    private var activitiesSection: some View {
        Shelf(id: "library.activities", title: "Actividades con cima", summary: "Las últimas salidas en las que coronaste",
              defaultExpanded: false) {
            ForEach(summitedActivities.prefix(10)) { activity in
                NavigationLink { ActivityDetailView(activity: activity) } label: { MountainActivityRow(activity: activity) }
                    .buttonStyle(.pressableCard)
            }
            NavigationLink { MountainActivitiesView() } label: {
                Text("Ver todas")
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.l) {
            if store.syncProgress == nil {
            EmptyStateView(
                icon: "mountain.2",
                title: "Tu biblioteca de cumbres",
                message: "Trae tus salidas y detectaremos las cimas que has pisado."
            )
            .padding(.top, Theme.Spacing.l)
            }
            if HealthKitService.isAvailable && !store.healthConnected {
                HealthConnectCard { Task { await store.connectHealth() } }
            }
            if store.polarAvailable && !store.polarConnected {
                PolarConnectCard { Task { await store.connectPolar() } }
            }
            Button { addingRoutes = true } label: { Label("Añadir rutas", systemImage: "plus") }
                .buttonStyle(.secondary)
            Text("Apple Health, tu historial de Strava, archivos GPX o desde otra app.")
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Navegando

/// Una ruta en marcha con la pantalla de navegación cerrada: lo que queda y volver a ella.
private struct NavigationBanner: View {
    @Environment(RouteNavigationSession.self) private var navigation

    var body: some View {
        Button { navigation.isPresented = true } label: {
            Card(elevation: .high) {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: navigation.state.offRoute ? "exclamationmark.triangle" : "figure.hiking")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Theme.Colors.accent)
                        .symbolEffect(.pulse, isActive: navigation.phase == .navigating)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(navigation.route?.displayTitle ?? "Ruta")
                            .font(.sarrio(16, .bold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(navigation.phase == .paused
                             ? "En pausa"
                             : "Quedan \(RouteNavigationAttributes.ContentState.distance(navigation.state.distanceRemaining)) · llegada \(navigation.arrival.formatted(date: .omitted, time: .shortened))")
                            .font(.sarrio(13))
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Text("Volver").font(.sarrio(14, .semibold)).foregroundStyle(Theme.Colors.accent)
                }
            }
        }
        .buttonStyle(.pressableCard)
        .padding(.top, Theme.Spacing.s)
    }
}

// MARK: - Héroe 3D

/// La cima más alta del usuario en relieve 3D, girando despacio, con las cifras grandes encima.
private struct SummitHero: View {
    var peak: PeakRef
    var summary: Library.Summary
    var elevationGain: Double

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Terrain3DView(center: peak.coordinate, distance: 3_200, summits: [peak], orbit: true, interactive: false)
                .allowsHitTesting(false)
            LinearGradient(colors: [.clear, .clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: Theme.Spacing.s + 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TU CIMA MÁS ALTA")
                        .font(.statLabel).tracking(1.2)
                        .foregroundStyle(.white.opacity(0.75))
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(peak.displayName)
                            .font(.sarrio(22, .semibold))
                            .foregroundStyle(.white)
                        if let ele = peak.ele {
                            Text("\(ele.groupedInteger) m")
                                .font(.sarrio(15, .bold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                // Cifras discretas, sin caja: solo texto sobre el degradado
                HStack(spacing: Theme.Spacing.l) {
                    HeroStat(label: "Picos", value: "\(summary.uniquePeaks)")
                    HeroStat(label: "Ascensiones", value: "\(summary.ascents)")
                    HeroStat(label: "Desnivel", value: elevationGain.groupedInteger, unit: "m")
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, 12)
        }
        .frame(height: 400)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .elevation(.high)
        .interactiveTilt(maxAngle: 6)
        .frame(height: 400)
        .padding(.top, Theme.Spacing.s)
    }
}

private struct HeroStat: View {
    var label: String
    var value: String
    var unit: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.sarrio(17, .semibold).monospacedDigit()).foregroundStyle(.white)
                if let unit { Text(unit).font(.sarrio(11, .medium)).foregroundStyle(.white.opacity(0.7)) }
            }
            Text(label.uppercased()).font(.sarrio(10, .medium)).tracking(0.8).foregroundStyle(.white.opacity(0.65))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

// MARK: - Estantes

/// Un estante de «Tus picos»: su silueta (también plegado) y sus picos, los 6 primeros y «Ver los N».
/// La silueta de una cordillera es su perfil real (en cuanto está: `RangeProfileStore`); la de los
/// demás, una cordillera estándar con el carácter de su altitud.
private struct PeakShelfView: View {
    var shelf: PeakShelves.Shelf
    var rows: [PeakShelfRow]
    var defaultExpanded: Bool
    var realProfile: Bool
    @State private var showsAll = false
    private static let preview = 6
    private var profiles: RangeProfileStore { .shared }

    private var profileKey: String { RangeProfileStore.key(for: shelf.items) }

    var body: some View {
        Shelf(id: "peaks.\(shelf.id)", title: shelf.title, summary: summary, defaultExpanded: defaultExpanded) {
            silhouette
                .task(id: realProfile ? profileKey : "") {
                    guard realProfile else { return }
                    profiles.request(key: profileKey, peaks: shelf.items.map { RangeProfile.Peak(lat: $0.lat, lon: $0.lon, ele: $0.ele) })
                }
        } content: {
            ForEach(showsAll ? rows : Array(rows.prefix(Self.preview))) { row in
                NavigationLink { PeakDetailView(group: row.full) } label: { PeakCard(group: row.shown) }
                    .buttonStyle(.pressableCard)
            }
            if rows.count > Self.preview {
                Button {
                    withAnimation(Theme.Motion.spring) { showsAll.toggle() }
                } label: {
                    Text(showsAll ? "Ver menos" : "Ver los \(rows.count)")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Por cordillera, su perfil real en cuanto está (con un fundido desde la estándar); si no, la
    /// cordillera estándar.
    private var silhouette: some View {
        let real = realProfile ? profiles.drawing(for: profileKey) : nil
        return ZStack {
            if let real {
                ShelfSilhouetteView(drawing: real)
                    .transition(.opacity)
            } else {
                ShelfSilhouetteView(drawing: profiles.standard(id: shelf.id, highest: shelf.highest))
                    .transition(.opacity)
            }
        }
    }

    /// «31 picos · 42 subidas · máx. 3.404 m»
    private var summary: String {
        var parts = [shelf.peakCount == 1 ? "1 pico" : "\(shelf.peakCount) picos"]
        if shelf.ascentCount > shelf.peakCount { parts.append("\(shelf.ascentCount) subidas") }
        if let highest = shelf.highest { parts.append("máx. \(highest.groupedInteger) m") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Tarjetas

private struct PeakCard: View {
    var group: PeakGroup

    var body: some View {
        Card(elevation: .low) {
            HStack(spacing: Theme.Spacing.m) {
                PeakBadge(count: group.ascents.count, ele: group.peak.ele)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.peak.displayName)
                        .font(.sarrio(17, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.sarrio(13))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                Spacer(minLength: 0)
                if let ele = group.peak.ele {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(ele.groupedInteger).font(.sarrio(20, .bold).monospacedDigit())
                        Text("m").font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
                    }
                    .foregroundStyle(Theme.Colors.textPrimary)
                }
            }
        }
    }

    private var subtitle: String {
        let last = group.lastAscent.formatted(date: .abbreviated, time: .omitted)
        return group.ascents.count == 1 ? last : "\(group.ascents.count) veces · última \(last)"
    }
}

private struct HealthConnectCard: View {
    var action: () -> Void

    var body: some View {
        Card(elevation: .medium) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                Image(systemName: "heart")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 32, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Conecta Apple Health")
                        .font(.sarrio(17, .bold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text("Leemos tus entrenos con GPS, también los de tu Apple Watch, y añadimos solas las cumbres nuevas.")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            Button("Conectar", action: action).buttonStyle(.primary).padding(.top, Theme.Spacing.xs)
        }
    }
}

private struct PolarConnectCard: View {
    var action: () -> Void

    var body: some View {
        Card(elevation: .medium) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 21, weight: .light))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 32, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Conecta Polar")
                        .font(.sarrio(17, .bold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text("Traemos los entrenos con GPS que subas a Polar Flow a partir de ahora y buscamos sus cumbres. Los anteriores, expórtalos desde Flow e impórtalos con +.")
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            Button("Conectar con Polar", action: action).buttonStyle(.primary).padding(.top, Theme.Spacing.xs)
        }
    }
}

/// Sincronización en vivo: qué fuente, cuántos entrenos ha encontrado (y de qué deportes), cuál
/// procesa ahora, cuánto falta y cuántas cumbres nuevas lleva.
private struct SyncStatusCard: View {
    var progress: SyncProgress

    var body: some View {
        Card(elevation: .medium) {
            HStack(spacing: Theme.Spacing.m) {
                ZStack {
                    Color.clear.frame(width: 28, height: 40)
                    if progress.phase == .done {
                        Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.Colors.accent)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Image(systemName: progress.source.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.Colors.accent)
                            .symbolEffect(.pulse, isActive: true)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.sarrio(16, .bold)).foregroundStyle(Theme.Colors.textPrimary)
                    Text(subtitle).font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
                if progress.total > 0 {
                    Text("\(progress.processed)/\(progress.total)")
                        .font(.sarrio(15, .bold).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .contentTransition(.numericText())
                }
            }
            if progress.phase == .searching {
                ProgressView().progressViewStyle(.linear).tint(Theme.Colors.accent)
            } else if progress.total > 0 {
                ProgressView(value: progress.fraction).progressViewStyle(.linear).tint(Theme.Colors.accent)
                    .animation(.easeOut(duration: 0.4), value: progress.fraction)
            }
            if !progress.sportsSummary.isEmpty || progress.newSummits > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if progress.newSummits > 0 {
                            chip("\(progress.newSummits) cumbres nuevas", icon: "mountain.2.fill", accent: true)
                        }
                        ForEach(progress.sportsSummary.prefix(4).map { $0.sport }, id: \.self) { sport in
                            chip("\(progress.bySport[sport] ?? 0) \(sport.title.lowercased())", icon: nil, accent: false)
                        }
                    }
                }
            }
        }
        .animation(Theme.Motion.spring, value: progress.phase)
    }

    private var title: String {
        if progress.source == .files {
            return switch progress.phase {
            case .searching, .processing: "Importando tus archivos"
            case .done: "Archivos importados"
            }
        }
        if progress.source == .stravaExport {
            return switch progress.phase {
            case .searching: "Abriendo tu exportación de Strava…"
            case .processing: "Importando tu historial de Strava"
            case .done: progress.total == 0 ? "Exportación de Strava sin rutas" : "Historial de Strava importado"
            }
        }
        return switch progress.phase {
        case .searching: "Buscando entrenos en \(progress.source.title)…"
        case .processing: "Sincronizando \(progress.source.title)"
        case .done:
            progress.total == 0 ? "\(progress.source.title) al día" : "\(progress.source.title) sincronizado"
        }
    }

    private var subtitle: String {
        switch progress.phase {
        case .searching: return "Un momento"
        case .processing:
            let now = progress.current.map { "Procesando \($0)" } ?? "Procesando"
            guard let remaining = progress.remaining else { return now }
            return now + " · \(Self.duration(remaining))"
        case .done:
            if progress.total == 0 {
                // Polar solo entrega lo subido a Flow después de conectar Sarrio
                switch progress.source {
                case .polar: return "Nada nuevo. Polar solo envía lo subido a Flow tras conectar Sarrio"
                case .stravaExport: return "El ZIP no trae actividades con GPS"
                case .files: return "No había archivos"
                case .health: return "No hay entrenos nuevos con GPS"
                }
            }
            return "\(progress.newActivities) actividades nuevas de \(progress.total) \(progress.source == .files ? "archivos" : "entrenos")"
        }
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "menos de 1 min" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "≈ \(minutes) min" : "≈ \(minutes / 60) h \(minutes % 60) min"
    }

    private func chip(_ text: String, icon: String?, accent: Bool) -> some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            Text(text).font(.sarrio(12, .semibold))
        }
        .foregroundStyle(accent ? .white : Theme.Colors.textPrimary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(accent ? AnyShapeStyle(Theme.Colors.accent) : AnyShapeStyle(Theme.Colors.groupedBackground), in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}

private struct ProgressPill: View {
    var text: String

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            ProgressView().controlSize(.small)
            Text(text).font(.sarrio(14, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
        .elevation(.medium)
    }
}
