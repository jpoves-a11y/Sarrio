import CoreLocation
import SarrioKit
import SwiftUI

// MARK: - ¿Hecha o por hacer?

/// Al importar un archivo suelto: ¿es una salida que has hecho o una ruta que quieres hacer?
/// La respuesta sugerida (sin horas o con fechas futuras → por hacer) va como botón principal.
struct ImportIntentSheet: View {
    var pending: LibraryStore.PendingImport
    var choose: (_ planned: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 6) {
                Text("¿La has hecho o la quieres hacer?")
                    .font(.sarrio(24, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(pending.name) · \((pending.distance / 1000).formatted(.number.precision(.fractionLength(1)))) km · \(pending.elevationGain.groupedInteger) m+")
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Spacing.l)

            VStack(spacing: Theme.Spacing.s) {
                option(
                    planned: false,
                    icon: "checkmark.seal",
                    title: "La he hecho",
                    detail: "Buscamos sus cumbres y la guardamos en tu biblioteca."
                )
                option(
                    planned: true,
                    icon: "map",
                    title: "La quiero hacer",
                    detail: "La guardamos en Por hacer, con sus cimas y el tiempo estimado."
                )
            }

            if pending.suggestsPlanned {
                Text("El archivo no trae las horas de una salida grabada: parece una ruta descargada.")
                    .font(.sarrio(13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Colors.page)
    }

    private func option(planned: Bool, icon: String, title: String, detail: String) -> some View {
        let suggested = planned == pending.suggestsPlanned
        return Button { choose(planned) } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .light))
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.sarrio(17, .bold))
                    Text(detail)
                        .font(.sarrio(14))
                        .opacity(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(suggested ? .white : Theme.Colors.textPrimary)
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                suggested ? AnyShapeStyle(Theme.Colors.accent) : AnyShapeStyle(Color.clear),
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .stroke(Theme.Colors.textPrimary.opacity(suggested ? 0 : 0.18), lineWidth: 1)
            )
        }
        .buttonStyle(.pressableCard)
    }
}

// MARK: - Lista «Por hacer»

/// Las rutas por hacer, en la pestaña Cumbres.
struct PlannedRoutesSection: View {
    @Environment(PlannedRoutesStore.self) private var routes
    @Environment(LibraryStore.self) private var library
    var addRoutes: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            if routes.routes.isEmpty {
                if routes.isLoading {
                    ProgressView().padding(.top, 80)
                } else {
                    EmptyStateView(
                        icon: "map",
                        title: "Rutas por hacer",
                        message: "Guarda aquí las rutas que quieres hacer: exporta el GPX de Wikiloc, Komoot o tu reloj y compártelo con Sarrio.",
                        actionTitle: "Añadir una ruta",
                        action: addRoutes
                    )
                    .padding(.top, Theme.Spacing.l)
                }
            } else {
                SectionHeader(title: "Por hacer")
                ForEach(Array(routes.routes.enumerated()), id: \.element.id) { index, route in
                    NavigationLink { PlannedRouteDetailView(route: route) } label: {
                        PlannedRouteCard(route: route, climbed: climbedPeakIds)
                    }
                    .buttonStyle(.pressableCard)
                    .scrollDepth()
                    .staggeredAppear(index)
                }
            }
        }
        .task { await routes.load() }
    }

    private var climbedPeakIds: Set<Int64> { Set((library.library?.ascents ?? []).map(\.peak.id)) }
}

struct PlannedRouteCard: View {
    var route: PlannedRoute
    var climbed: Set<Int64>

    var body: some View {
        Card(elevation: .low) {
            VStack(alignment: .leading, spacing: 2) {
                Text(route.displayTitle)
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(route.sport.title) · unas \(route.estimatedDuration.hoursAndMinutes)")
                    .font(.sarrio(13))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            StatRow(stats: [
                ("Distancia", ((route.distanceM ?? 0) / 1000).formatted(.number.precision(.fractionLength(1))), "km"),
                ("Desnivel", (route.elevGainM ?? 0).groupedInteger, "m"),
                ("Cimas", "\(route.peaks.count)", nil),
            ])
            .padding(.top, Theme.Spacing.xs)
            if !route.peaks.isEmpty {
                PeakChips(peaks: route.peaks, climbed: climbed)
            }
        }
    }
}

/// Las cimas de una ruta; las que nunca has subido, en el color de acento.
private struct PeakChips: View {
    var peaks: [PeakRef]
    var climbed: Set<Int64>

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(peaks) { peak in
                    let isNew = !climbed.contains(peak.id)
                    HStack(spacing: 4) {
                        if isNew { Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)) }
                        Text(peak.displayName).font(.sarrio(12, .semibold))
                    }
                    .foregroundStyle(isNew ? .white : Theme.Colors.textPrimary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(
                        isNew ? AnyShapeStyle(Theme.Colors.accent) : AnyShapeStyle(Theme.Colors.groupedBackground),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                    )
                }
            }
        }
    }
}

// MARK: - Ficha de una ruta

/// Relieve 3D de la ruta, cifras, perfil y cimas con la hora a la que llegarías.
struct PlannedRouteDetailView: View {
    var route: PlannedRoute
    @Environment(PlannedRoutesStore.self) private var store
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var points: [TrackPoint] = []
    @State private var plan: ReplayPlan?
    @State private var profileFraction: Double?
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var errorMessage: String?
    /// Hora de salida para calcular a qué hora llegas a cada cima.
    @State private var departure = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: .now) ?? .now

    private var current: PlannedRoute { store.routes.first { $0.id == route.id } ?? route }
    private var coordinates: [CLLocationCoordinate2D] { points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                map
                header.padding(.horizontal, Theme.Spacing.m)
                VStack(spacing: Theme.Spacing.l) {
                    if let plan {
                        Card(elevation: .low) {
                            SectionHeader(title: "Perfil")
                            ScrubbableProfile(plan: plan, fraction: $profileFraction)
                        }
                        .staggeredAppear(1)
                    }
                    if !current.peaks.isEmpty { peaksCard.staggeredAppear(2) }
                    Text("Tiempo estimado con el método MIDE (4 km/h en llano, 400 m/h subiendo y 600 m/h bajando), sin paradas. Tu ritmo puede ser otro.")
                        .font(.sarrio(12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Theme.Spacing.m)
            }
            .padding(.bottom, Theme.Spacing.xl)
        }
        .background(Theme.Colors.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button { newTitle = current.title ?? ""; renaming = true } label: { Label("Cambiar nombre", systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Borrar ruta", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Opciones de la ruta")
        }
        .alert("Nombre de la ruta", isPresented: $renaming) {
            TextField("Nombre", text: $newTitle)
            Button("Guardar") { Task { await store.rename(current, to: newTitle) } }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog("¿Borrar esta ruta?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) {
                Task {
                    await store.delete(current)
                    dismiss()
                }
            }
        }
        .alert("Algo no ha ido bien", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task { await load() }
    }

    private var map: some View {
        ZStack {
            if let box = current.bbox {
                Terrain3DView(center: box.center, distance: 6_000, segments: coordinates.isEmpty ? [] : [coordinates],
                              summits: current.peaks, orbit: false, interactive: true, fit: coordinates)
            } else {
                Theme.Colors.groupedBackground
            }
        }
        .frame(height: 320)
        .clipped()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text("POR HACER · \(current.sport.title.uppercased())")
                    .font(.statLabel).tracking(1.2)
                    .foregroundStyle(Theme.Colors.accent)
                Text(current.displayTitle)
                    .font(.sarrio(26, .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
                figure(((current.distanceM ?? 0) / 1000).formatted(.number.precision(.fractionLength(1))), "km")
                figure((current.elevGainM ?? 0).groupedInteger, "m+")
                figure(current.estimatedDuration.hoursAndMinutes, "estimado")
            }
        }
        .staggeredAppear(0)
    }

    private func figure(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.sarrio(28, .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.6)
            Text(unit).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    private var peaksCard: some View {
        let climbed = Set((library.library?.ascents ?? []).map(\.peak.id))
        return Card(elevation: .low) {
            HStack {
                SectionHeader(title: "Cimas de la ruta")
                DatePicker("Salida", selection: $departure, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .font(.sarrio(14))
            }
            ForEach(orderedPeaks, id: \.peak.id) { item in
                HStack(spacing: Theme.Spacing.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.peak.displayName)
                            .font(.sarrio(17, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !climbed.contains(item.peak.id) {
                            Text("Nueva para ti")
                                .font(.sarrio(12, .semibold))
                                .foregroundStyle(Theme.Colors.accent)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if let ele = item.peak.ele {
                            Text("\(ele.groupedInteger) m").font(.sarrio(17, .bold).monospacedDigit())
                        }
                        if let time = item.time {
                            Text("hacia las \(departure.addingTimeInterval(time).formatted(date: .omitted, time: .shortened))")
                                .font(.sarrio(13))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    /// Las cimas en el orden en que se pasan, con el tiempo MIDE hasta cada una.
    private var orderedPeaks: [(peak: PeakRef, time: TimeInterval?)] {
        current.peaks
            .map { peak in (peak, points.isEmpty ? nil : RouteEstimate.timeToReach(latitude: peak.lat, longitude: peak.lon, along: points)) }
            .sorted { ($0.1 ?? 0) < ($1.1 ?? 0) }
    }

    private func load() async {
        do {
            let loaded = try await store.track(for: route)
            let built = ReplayPlan(track: loaded, summits: current.peaks.map { GeoPoint(lat: $0.lat, lon: $0.lon) })
            withAnimation(Theme.Motion.spring) {
                points = loaded
                plan = built
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
