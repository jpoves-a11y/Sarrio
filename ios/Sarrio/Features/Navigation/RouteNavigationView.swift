import SarrioKit
import SwiftUI

/// Pantalla completa mientras sigues una ruta: el mapa 3D, lo que queda arriba en grande y los
/// controles abajo. Se puede cerrar (la navegación sigue) y volver desde la banda de Cumbres.
struct RouteNavigationView: View {
    @Environment(RouteNavigationSession.self) private var session
    @State private var style: NavigationMapStyle = .preferred
    @State private var recenterToken = 0
    @State private var confirmFinish = false
    @State private var showsSummary = false

    var body: some View {
        @Bindable var session = session
        ZStack {
            if let route = session.route {
                NavigationMapView(
                    points: session.points,
                    peaks: route.peaks,
                    distanceDone: session.state.distanceDone,
                    snapped: session.state.snapped,
                    style: style,
                    recenterToken: recenterToken
                )
                .ignoresSafeArea()
            }
            VStack(spacing: Theme.Spacing.s) {
                topBar
                hud
                Spacer()
                controls
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.s)

            if session.batterySaver { BatterySaverView() .transition(.opacity) }
        }
        .animation(Theme.Motion.spring, value: session.batterySaver)
        .animation(Theme.Motion.spring, value: session.state.offRoute)
        .confirmationDialog("¿Terminar la ruta?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Terminar y guardar") {
                session.finish()
                showsSummary = true
            }
            Button("Seguir", role: .cancel) {}
        } message: {
            Text("Paramos el GPS y te enseñamos tu salida para guardarla.")
        }
        .alert("Batería baja", isPresented: $session.lowBatteryWarning) {
            Button("Modo ahorro") { session.setBatterySaver(true) }
            Button("Ahora no", role: .cancel) {}
        } message: {
            Text("Te queda menos del 20 %. El modo ahorro apaga el mapa y deja que el iPhone bloquee la pantalla; el GPS y los avisos siguen.")
        }
        .sheet(isPresented: $showsSummary) {
            if let recording = session.recording {
                RecordingSummaryView(recording: recording) { session.close() }
                    .interactiveDismissDisabled()
            }
        }
        .onChange(of: session.state.arrived) { _, arrived in
            if arrived { confirmFinish = true }
        }
    }

    // MARK: Arriba

    private var topBar: some View {
        HStack {
            Button { session.isPresented = false } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel("Minimizar (la navegación sigue)")
            Spacer()
            if session.phase == .paused {
                Text("EN PAUSA")
                    .font(.statLabel).tracking(1.2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
            }
        }
    }

    private var hud: some View {
        Card(elevation: .high) {
            if session.state.offRoute {
                Label("Te has salido de la ruta · a \(Int(session.state.distanceToRoute.rounded())) m", systemImage: "exclamationmark.triangle")
                    .font(.sarrio(15, .bold))
                    .foregroundStyle(Theme.Colors.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
                figure(RouteNavigationAttributes.ContentState.distance(session.state.distanceRemaining), "quedan")
                figure("\(session.state.gainRemaining.groupedInteger) m", "por subir")
                figure(session.arrival.formatted(date: .omitted, time: .shortened), "llegada")
            }
            ProgressView(value: session.state.fraction).progressViewStyle(.linear).tint(Theme.Colors.accent)
            if let next = session.nextSummit {
                HStack(spacing: 6) {
                    Image(systemName: "mountain.2").font(.system(size: 13, weight: .regular)).foregroundStyle(Theme.Colors.accent)
                    Text("\(next.peak.displayName) a \(RouteNavigationAttributes.ContentState.distance(next.distance))")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if session.arrivesAfterDark, let sunset = session.sunset {
                Label("Anochece a las \(sunset.formatted(date: .omitted, time: .shortened)): llegarías con poca luz", systemImage: "sunset")
                    .font(.sarrio(13, .medium))
                    .foregroundStyle(Theme.Colors.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.location == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Buscando señal GPS…").font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
                }
            }
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.sarrio(26, .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    // MARK: Abajo

    private var controls: some View {
        HStack(spacing: Theme.Spacing.s) {
            roundButton(style.next.icon, label: "Mapa de \(style.next.title.lowercased())") {
                style = style.next
            }
            roundButton("location.north.line", label: "Centrar en mí") { recenterToken += 1 }
            roundButton("moon", label: "Modo ahorro") { session.setBatterySaver(true) }
            Spacer(minLength: 0)
            Button {
                session.phase == .paused ? session.resume() : session.pause()
            } label: {
                Image(systemName: session.phase == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 52, height: 52)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel(session.phase == .paused ? "Seguir" : "Pausar")
            Button { confirmFinish = true } label: {
                Text("Terminar")
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 52)
                    .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
        }
        .sensoryFeedback(.selection, trigger: style)
    }

    private func roundButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 44, height: 44)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .elevation(.medium)
        }
        .accessibilityLabel(label)
    }
}

/// Modo ahorro: sin mapa, en negro, con lo esencial en grande. iOS puede bloquear la pantalla; el
/// GPS, los avisos y la Live Activity siguen.
private struct BatterySaverView: View {
    @Environment(RouteNavigationSession.self) private var session

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: Theme.Spacing.l) {
                Spacer()
                if session.state.offRoute {
                    Label("Te has salido de la ruta", systemImage: "exclamationmark.triangle")
                        .font(.sarrio(17, .bold))
                        .foregroundStyle(Theme.Colors.accent)
                }
                Text(RouteNavigationAttributes.ContentState.distance(session.state.distanceRemaining))
                    .font(.sarrio(64, .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                Text("quedan · \(session.state.gainRemaining.groupedInteger) m por subir · llegada \(session.arrival.formatted(date: .omitted, time: .shortened))")
                    .font(.sarrio(15, .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                if let next = session.nextSummit {
                    Text("\(next.peak.displayName) a \(RouteNavigationAttributes.ContentState.distance(next.distance))")
                        .font(.sarrio(17, .semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Button("Ver el mapa") { session.setBatterySaver(false) }
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .padding(.bottom, Theme.Spacing.xl)
            }
            .padding(Theme.Spacing.m)
        }
    }
}

/// Al terminar (o al recuperar una salida que quedó sin guardar): las cifras, las cumbres
/// detectadas y guardarla, también en Apple Health si quieres.
struct RecordingSummaryView: View {
    var recording: RouteRecording
    var onClose: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(PlannedRoutesStore.self) private var plannedRoutes
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(\.dismiss) private var dismiss
    @State private var summits: [DetectedSummit] = []
    @State private var saveToHealth = false
    @State private var removeFromPlanned = false
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var errorMessage: String?

    private var hasTrack: Bool { recording.points.count >= 2 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hasTrack ? "Tu salida" : "No se ha grabado el recorrido")
                        .font(.sarrio(26, .bold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text(recording.title ?? recording.sport.title)
                        .font(.sarrio(15))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Theme.Spacing.l)

                if hasTrack {
                    StatRow(stats: [
                        ("Distancia", (recording.distance / 1000).formatted(.number.precision(.fractionLength(1))), "km"),
                        ("Desnivel", recording.track.elevationGain().groupedInteger, "m"),
                        ("Tiempo", recording.duration.hoursAndMinutes, nil),
                    ])
                    if !summits.isEmpty {
                        VStack(spacing: 0) {
                            SectionHeader(title: "Cumbres")
                            ForEach(summits, id: \.peak.id) { summit in
                                HStack {
                                    Text(summit.peak.nameEs ?? summit.peak.name)
                                        .font(.sarrio(17, .semibold))
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                    Spacer()
                                    if let ele = summit.peak.ele {
                                        Text("\(ele.groupedInteger) m").font(.sarrio(17, .bold).monospacedDigit())
                                    }
                                }
                                .padding(.vertical, Theme.Spacing.s)
                            }
                        }
                    }
                    VStack(spacing: 0) {
                        if HealthKitService.isAvailable {
                            Toggle(isOn: $saveToHealth) {
                                Text("Guardar también en Apple Health").font(.sarrio(16, .medium))
                            }
                            .padding(.vertical, Theme.Spacing.s)
                        }
                        if recording.routeId != nil {
                            Toggle(isOn: $removeFromPlanned) {
                                Text("Quitarla de Por hacer").font(.sarrio(16, .medium))
                            }
                            .padding(.vertical, Theme.Spacing.s)
                        }
                    }
                    .tint(Theme.Colors.accent)
                    Button {
                        Task { await save() }
                    } label: {
                        if saving { ProgressView().tint(.white) } else { Text("Guardar salida") }
                    }
                    .buttonStyle(.primary)
                    .disabled(saving)
                }
                Button(hasTrack ? "Descartar" : "Cerrar", role: hasTrack ? .destructive : nil) {
                    if hasTrack { confirmDiscard = true } else { close() }
                }
                .font(.sarrio(16, .medium))
                .frame(maxWidth: .infinity)
                .disabled(saving)
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Colors.page)
        .confirmationDialog("¿Descartar la salida?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Descartar", role: .destructive) { close() }
        } message: {
            Text("No se guardará el recorrido grabado.")
        }
        .alert("No se ha podido guardar", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            guard hasTrack else { return }
            summits = (try? await peakPackStore.detectSummits(in: recording.points)) ?? []
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await library.sync.saveRecorded(recording)
        } catch {
            errorMessage = error is URLError
                ? "Sin conexión. La salida se queda en el iPhone: vuelve a guardarla cuando tengas cobertura (Sarrio te la ofrecerá al abrirla)."
                : error.localizedDescription
            return
        }
        if saveToHealth, let start = recording.points.first?.time, let end = recording.points.last?.time {
            try? await library.sync.healthKit.saveWorkout(
                points: recording.points, sport: recording.sport, start: start, end: end,
                distance: recording.distance, recordingId: recording.id
            )
        }
        if removeFromPlanned, let routeId = recording.routeId, let route = plannedRoutes.routes.first(where: { $0.id == routeId }) {
            await plannedRoutes.delete(route)
        }
        await library.load()
        close()
    }

    private func close() {
        onClose()
        dismiss()
    }
}
