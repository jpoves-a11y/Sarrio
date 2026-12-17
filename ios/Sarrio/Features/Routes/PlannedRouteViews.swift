import CoreLocation
import SarrioKit
import SwiftUI

// MARK: - ¿Hecha o por hacer?

/// Al importar un archivo suelto. Si el archivo deja claro lo que es (`TrackOrigin`), una tarjeta con
/// dónde va y lo que se ha visto en él, para confirmar o cambiarlo; si no, la pregunta, con la
/// opción más probable destacada.
struct ImportIntentSheet: View {
    var pending: LibraryStore.PendingImport
    var choose: (_ planned: Bool) -> Void

    private var reading: TrackOrigin.Reading { pending.reading }
    private var detected: Bool? {
        switch reading.verdict {
        case .planned: true
        case .done: false
        case .unsure: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if let planned = detected { verdict(planned) } else { question }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Colors.page)
    }

    // MARK: Lo dice el archivo

    private func verdict(_ planned: Bool) -> some View {
        // Si lo eligió el usuario en el +, el archivo le lleva la contraria: se le cuenta y elige
        let contradicts = pending.requested != nil
        let title = contradicts
            ? (planned ? "Parece una ruta para hacer" : "Parece una salida que has hecho")
            : (planned ? "La guardamos en Por hacer" : "La añadimos a tus salidas")
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(planned ? "RUTA PARA HACER" : "SALIDA TUYA")
                    .font(.sarrio(12, .semibold)).tracking(1.2)
                    .foregroundStyle(Theme.Colors.accent)
                Text(title)
                    .font(.sarrio(24, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary)
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Spacing.l)
            VStack(spacing: 0) {
                ForEach(facts, id: \.label) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                        Text(fact.label)
                            .font(.sarrio(14, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .frame(width: 92, alignment: .leading)
                        Text(fact.value)
                            .font(.sarrio(14))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button(contradicts ? (planned ? "Guardarla en Por hacer" : "Añadirla a mis salidas") : "Vale") { choose(planned) }
                    .buttonStyle(.primary)
                Button(planned ? (contradicts ? "Añadirla a mis salidas" : "La he hecho yo")
                               : (contradicts ? "Guardarla en Por hacer" : "Es para hacer")) { choose(!planned) }
                    .buttonStyle(.secondary)
            }
        }
    }

    private var summary: String {
        "\(pending.name) · \((pending.distance / 1000).formatted(.number.precision(.fractionLength(1)))) km · \(pending.elevationGain.groupedInteger) m+"
    }

    /// Lo que se ha visto en el archivo, en pocas palabras.
    private var facts: [(label: String, value: String)] {
        var out: [(label: String, value: String)] = []
        if let site = reading.site { out.append(("De dónde viene", site)) }
        if let duration = reading.duration, let speed = reading.averageSpeed {
            let km = (reading.distance / 1000).formatted(.number.precision(.fractionLength(0 ... 1)))
            let kmh = speed.formatted(.number.precision(.fractionLength(1)))
            if reading.reason == .impossibleSpeed {
                out.append(("Horas", "\(Int((duration / 3600).rounded())) h para \(km) km: \(kmh) km/h de media"))
            } else {
                out.append(("Horas", "\(Self.duration(duration)), a \(kmh) km/h"))
            }
        } else {
            out.append(("Horas", "sin horas"))
        }
        let points = reading.pointCount.formatted(.number.grouping(.automatic))
        if let interval = reading.interval, interval <= 60 {
            out.append(("Puntos", interval <= 1.5 ? "\(points), uno cada segundo" : "\(points), uno cada \(Int(interval.rounded())) s"))
        } else {
            out.append(("Puntos", "\(points), uno cada \(Int(reading.pointSpacing.rounded())) m"))
        }
        if !reading.sensors.isEmpty {
            let names: [TrackClues.Sensor: String] = [.heartRate: "pulso", .cadence: "cadencia", .power: "potencia", .temperature: "temperatura"]
            out.append(("Sensores", TrackClues.Sensor.allCases.filter(reading.sensors.contains).compactMap { names[$0] }.joined(separator: ", ")))
        }
        if detected == false, let start = reading.start {
            out.append(("Fecha", start.formatted(.dateTime.day().month(.abbreviated).year())))
        }
        return out
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    // MARK: No está claro: se pregunta

    private var question: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 6) {
                Text("¿La has hecho o la quieres hacer?")
                    .font(.sarrio(24, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary)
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
        }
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
                        message: "Elige una cima y desde dónde sales, y te trazamos la ruta por senderos. También puedes traer un GPX.",
                        actionTitle: "Diseñar una ruta",
                        action: { routes.plannerRequest = .init() }
                    )
                    .padding(.top, Theme.Spacing.l)
                    Button("Traer un GPX", action: addRoutes)
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                }
            } else {
                HStack {
                    SectionHeader(title: "Por hacer")
                    Button { routes.plannerRequest = .init() } label: {
                        Label("Diseñar", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.sarrio(14, .semibold))
                            .foregroundStyle(Theme.Colors.accent)
                    }
                }
                ForEach(Array(routes.routes.enumerated()), id: \.element.id) { index, route in
                    NavigationLink { PlannedRouteDetailView(route: route) } label: {
                        PlannedRouteCard(route: route, climbed: climbedPeakIds, downloaded: isDownloaded(route))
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

    private func isDownloaded(_ route: PlannedRoute) -> Bool {
        if case .ready? = routes.offline[route.id] { return true }
        return false
    }
}

struct PlannedRouteCard: View {
    var route: PlannedRoute
    var climbed: Set<Int64>
    var downloaded = false

    var body: some View {
        Card(elevation: .low) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(route.displayTitle)
                        .font(.sarrio(16, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if downloaded {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Theme.Colors.accent)
                            .accessibilityLabel("Descargada para usar sin conexión")
                    }
                }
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
    @Environment(RouteNavigationSession.self) private var navigation
    @AppStorage("nav.safetyAccepted") private var safetyAccepted = false
    @State private var showsSafety = false
    @State private var showsFlyover = false
    @State private var confirmRemoveOffline = false
    /// Día y hora de salida: para la hora de llegada a cada cima, la puesta de sol, el tiempo y el vuelo.
    @State private var departure = Self.defaultDeparture

    /// Mañana a las 8:00 (o hoy, si aún no son las 8).
    private static var defaultDeparture: Date {
        let calendar = Calendar.current
        let todayAt8 = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: .now) ?? .now
        return todayAt8 > .now ? todayAt8 : calendar.date(byAdding: .day, value: 1, to: todayAt8) ?? todayAt8
    }

    private var current: PlannedRoute { store.routes.first { $0.id == route.id } ?? route }
    private var coordinates: [CLLocationCoordinate2D] { points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                map
                header.padding(.horizontal, Theme.Spacing.m)
                actions.padding(.horizontal, Theme.Spacing.m)
                VStack(spacing: Theme.Spacing.l) {
                    dayCard.staggeredAppear(1)
                    if !points.isEmpty, departure.timeIntervalSinceNow < 9.5 * 86_400, departure.timeIntervalSinceNow > -86_400,
                       let box = current.bbox {
                        // El pronóstico por horas de WeatherKit (hasta 10 días)
                        ActivityWeatherSection(
                            activityId: "route-\(current.id)-\(Int(departure.timeIntervalSince1970 / 3_600))",
                            center: box.center,
                            start: departure,
                            end: departure.addingTimeInterval(current.estimatedDuration),
                            summit: highestPeak.map { (name: $0.peak.displayName, at: departure.addingTimeInterval($0.time)) }
                        )
                        .staggeredAppear(2)
                    }
                    offlineCard.staggeredAppear(2)
                    if let plan {
                        Card(elevation: .low) {
                            SectionHeader(title: "Perfil")
                            ScrubbableProfile(plan: plan, fraction: $profileFraction)
                        }
                        .staggeredAppear(1)
                    }
                    if !current.peaks.isEmpty { peaksCard.staggeredAppear(2) }
                    if let stats = current.stats { RouteStatsSection(stats: stats).staggeredAppear(3) }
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
                if current.isDesigned {
                    Button { store.plannerRequest = .init(route: current) } label: { Label("Editar ruta", systemImage: "slider.horizontal.3") }
                        .disabled(current.waypoints == nil)
                }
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
        .alert("Antes de salir", isPresented: $showsSafety) {
            Button("Entendido, empezar") {
                safetyAccepted = true
                Task { await navigation.start(route: current, points: points) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Sarrio es una ayuda, no sustituye a un mapa ni a tu criterio. Lleva batería de sobra, mira el tiempo y dile a alguien adónde vas. Descarga la ruta si no habrá cobertura.")
        }
        .alert("No se pudo empezar", isPresented: Binding(
            get: { navigation.errorMessage != nil },
            set: { if !$0 { navigation.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(navigation.errorMessage ?? "")
        }
        .confirmationDialog("¿Borrar el mapa descargado?", isPresented: $confirmRemoveOffline, titleVisibility: .visible) {
            Button("Borrar mapa", role: .destructive) { store.removeOffline(current) }
        } message: {
            Text("La ruta se queda en Por hacer; solo se libera el espacio del mapa.")
        }
        .fullScreenCover(isPresented: $showsFlyover) {
            ZStack(alignment: .topTrailing) {
                ActivityReplayView(
                    activityId: "route-\(current.id)-\(Int(departure.timeIntervalSince1970 / 3_600))",
                    segments: [RouteEstimate.timed(points, departure: departure)],
                    summits: current.peaks,
                    start: departure,
                    end: departure.addingTimeInterval(current.estimatedDuration),
                    height: nil
                )
                Button { showsFlyover = false } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                }
                .padding(.trailing, Theme.Spacing.m)
                .padding(.top, Theme.Spacing.s)
                .accessibilityLabel("Cerrar el vuelo")
            }
        }
        .task { await load() }
        .task { await store.loadDetails(current) }
        // Editada en el diseñador: el recorrido nuevo
        .onChange(of: current.updatedAt) { _, _ in Task { await load() } }
        .task { await store.refreshOfflineSize(current) }
    }

    // MARK: Iniciar y vuelo

    private var actions: some View {
        VStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                Button {
                    if navigation.isActive {
                        navigation.isPresented = true
                    } else if safetyAccepted {
                        Task { await navigation.start(route: current, points: points) }
                    } else {
                        showsSafety = true
                    }
                } label: {
                    Label(navigation.isActive && navigation.route?.id == current.id ? "Volver a la ruta" : "Iniciar ruta", systemImage: "figure.hiking")
                }
                .buttonStyle(.primary)
                .disabled(points.count < 2 || (navigation.isActive && navigation.route?.id != current.id))
                Button { showsFlyover = true } label: {
                    Label("Ver el vuelo", systemImage: "view.3d")
                }
                .buttonStyle(.secondary)
                .disabled(points.count < 2)
            }
            // Las diseñadas en Sarrio se pueden editar
            if current.isDesigned {
                Button { store.plannerRequest = .init(route: current) } label: {
                    Label("Editar ruta", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.secondary)
                .disabled(current.waypoints == nil)
            }
        }
        .staggeredAppear(1)
    }

    // MARK: El día de la salida

    /// La hora de salida, a qué hora llegas a la cima más alta y a la vuelta, y la luz que queda.
    private var dayCard: some View {
        let end = departure.addingTimeInterval(current.estimatedDuration)
        let start = points.first.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
        let sunset = start.flatMap { SunPosition.sunset(at: $0, on: departure) }
        let sunrise = start.flatMap { SunPosition.sunrise(at: $0, on: departure) }
        let late = sunset.map { end > $0.addingTimeInterval(-30 * 60) } ?? false
        let early = sunrise.map { departure < $0 } ?? false
        return Card(elevation: .low) {
            HStack {
                SectionHeader(title: "El día de la salida")
                DatePicker("Salida", selection: $departure, in: Date().addingTimeInterval(-86_400)..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .font(.sarrio(14))
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
                timeFigure(departure, "salida")
                if let top = highestPeak { timeFigure(departure.addingTimeInterval(top.time), "cima") }
                timeFigure(end, "vuelta")
            }
            if let sunrise, let sunset {
                Label("Amanece a las \(sunrise.formatted(date: .omitted, time: .shortened)) y anochece a las \(sunset.formatted(date: .omitted, time: .shortened))", systemImage: "sun.horizon")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if late {
                Label("Volverías con poca luz o ya de noche: sal antes o lleva frontal.", systemImage: "moon.stars")
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else if early {
                Label("Saldrías antes de que amanezca: lleva frontal.", systemImage: "flashlight.on.fill")
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func timeFigure(_ date: Date, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(date.formatted(date: .omitted, time: .shortened))
                .font(.sarrio(22, .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.6)
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    /// La cima más alta de la ruta y cuánto se tarda en llegar a ella.
    private var highestPeak: (peak: PeakRef, time: TimeInterval)? {
        orderedPeaks
            .compactMap { item in item.time.map { (peak: item.peak, time: $0) } }
            .max { ($0.peak.ele ?? 0) < ($1.peak.ele ?? 0) }
    }

    // MARK: Sin conexión

    private var offlineCard: some View {
        Card(elevation: .low) {
            SectionHeader(title: "Sin conexión")
            switch store.offline[current.id] {
            case .none:
                Button { Task { await store.downloadOffline(current) } } label: {
                    Label("Descargar para usar sin conexión", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.secondary)
                .disabled(points.count < 2)
                Text("Guarda en el iPhone el mapa de satélite y el de senderos, con el relieve, a lo largo de la ruta. Mejor con wifi: pueden ser más de 100 MB.")
                    .font(.sarrio(13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case let .downloading(fraction)?:
                ProgressView(value: fraction).progressViewStyle(.linear).tint(Theme.Colors.accent)
                Text("Descargando el mapa… \(Int((fraction * 100).rounded())) %")
                    .font(.sarrio(13, .medium).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textSecondary)
            case let .ready(size)?:
                HStack {
                    Label(size.map { "Descargada · \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file))" } ?? "Descargada",
                          systemImage: "checkmark.circle")
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                    Spacer()
                    Button("Borrar") { confirmRemoveOffline = true }
                        .font(.sarrio(14, .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
        }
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
                if newPeaks > 0 {
                    Label(newPeaks == 1 ? "1 cima nueva para ti" : "\(newPeaks) cimas nuevas para ti", systemImage: "sparkle")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                }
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

    private var newPeaks: Int {
        let climbed = Set((library.library?.ascents ?? []).map(\.peak.id))
        return current.peaks.filter { !climbed.contains($0.id) }.count
    }

    private var peaksCard: some View {
        let climbed = Set((library.library?.ascents ?? []).map(\.peak.id))
        return Card(elevation: .low) {
            SectionHeader(title: "Cimas de la ruta")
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
