import ARKit
import SarrioKit
import SceneKit
import SwiftUI

/// «Picos a la vista»: apuntas con la cámara a las montañas y Sarrio dibuja sus crestas y pone el
/// nombre a los picos que tienes delante (con tu bandera si ya los has subido). Al tocar uno, su
/// vuelo en 3D y sus cifras. La calibración, automática (con la línea de las montañas) o a mano.
struct PeakFinderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(LibraryStore.self) private var library
    @State private var model: PeakFinderModel?
    @State private var dragStart: (heading: Double, pitch: Double)?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                ARCameraView(session: model.session)
                    .ignoresSafeArea()
                GeometryReader { geo in
                    PeakFinderOverlay(model: model, climbed: Set(library.peakGroups.map(\.id)))
                        .onAppear { model.viewport = geo.size }
                        .onChange(of: geo.size) { _, size in model.viewport = size }
                        .contentShape(Rectangle())
                        // Arrastrar: ajuste a mano (las crestas siguen al dedo)
                        .gesture(DragGesture(minimumDistance: 8)
                            .onChanged { value in
                                if dragStart == nil { dragStart = (model.heading, model.pitch) }
                                if let dragStart { model.adjust(from: dragStart, translation: value.translation) }
                            }
                            .onEnded { _ in dragStart = nil })
                }
                .ignoresSafeArea()
                .opacity(model.phase == .ready ? 1 : 0)

                chrome(model)
                cover(model)
            }
        }
        .statusBarHidden()
        .task {
            let model = PeakFinderModel(peakStore: peakPackStore)
            self.model = model
            await model.start()
        }
        .onDisappear { model?.stop() }
        .sheet(item: Binding(get: { model?.selected }, set: { model?.selected = $0 })) { sighted in
            PeakSightSheet(sighted: sighted)
        }
    }

    // MARK: Arriba y abajo

    private func chrome(_ model: PeakFinderModel) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            ZStack {
                if model.phase == .ready {
                    VStack(spacing: 0) {
                        Text("\(Sight.cardinal(model.facing)) \(Int(model.facing.rounded()) % 360)°")
                            .font(.sarrio(20, .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                        Text("PICOS A LA VISTA")
                            .font(.sarrio(10, .semibold))
                            .tracking(1.4)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                }
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                    .accessibilityLabel("Cerrar")
                    Spacer()
                }
            }
            if let panorama = model.panorama, model.phase == .ready {
                if !panorama.hasTerrain {
                    notice("Sin el relieve de esta zona (sin conexión): algunos picos pueden estar tapados.")
                } else if panorama.peaks.isEmpty {
                    notice("No hay picos con nombre a la vista desde aquí.")
                }
            }
            Spacer()
            if model.phase == .ready { calibrationBar(model) }
        }
        .padding(Theme.Spacing.m)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.sarrio(13, .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }

    /// Automático (con la línea de las montañas) o manual (arrastrando), para probar los dos.
    private func calibrationBar(_ model: PeakFinderModel) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            Text(status(model))
                .font(.sarrio(13, .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
            HStack(spacing: Theme.Spacing.s) {
                ForEach(PeakFinderModel.Calibration.allCases) { mode in
                    Button {
                        withAnimation(Theme.Motion.spring) { model.calibration = mode }
                    } label: {
                        Text(mode.title)
                            .font(.sarrio(14, .semibold))
                            .foregroundStyle(model.calibration == mode ? .white : .white.opacity(0.7))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(model.calibration == mode ? AnyShapeStyle(Theme.Colors.accent) : AnyShapeStyle(Color.black.opacity(0.4)),
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                    }
                }
                Button { withAnimation(Theme.Motion.spring) { model.resetCalibration() } } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 36)
                        .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                }
                .accessibilityLabel("Restablecer el ajuste")
            }
        }
        .sensoryFeedback(.selection, trigger: model.calibration)
        .sensoryFeedback(.success, trigger: model.autoState) { _, new in new == .locked }
    }

    private func status(_ model: PeakFinderModel) -> String {
        switch model.calibration {
        case .manual:
            return "Arrastra para encajar las crestas con las montañas"
        case .automatic:
            switch model.autoState {
            case .searching: return "Buscando la línea de las montañas…"
            case .locked: return "Encajado con la línea de las montañas"
            case .unclear: return "No se ve bien el horizonte: prueba el ajuste manual"
            }
        }
    }

    // MARK: Mientras arranca

    @ViewBuilder
    private func cover(_ model: PeakFinderModel) -> some View {
        switch model.phase {
        case .ready:
            EmptyView()
        case .starting, .locating:
            message(icon: "location", title: "Buscando dónde estás…", text: "Con cielo abierto el GPS tarda unos segundos.", progress: nil)
        case .loading(let fraction):
            message(icon: "mountain.2", title: "Preparando las montañas de alrededor…",
                    text: "Se guardan en el iPhone: la próxima vez, aquí, sin conexión.", progress: fraction)
        case .denied(let text):
            message(icon: "exclamationmark.triangle", title: "Falta un permiso", text: text, progress: nil, settings: true)
        case .unsupported:
            message(icon: "iphone.slash", title: "Este iPhone no puede", text: "«Picos a la vista» necesita un iPhone con ARKit.", progress: nil)
        }
    }

    private func message(icon: String, title: String, text: String, progress: Double?, settings: Bool = false) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            if let progress {
                ProgressRing(fraction: progress).frame(width: 46, height: 46)
            } else {
                Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.Colors.accent)
            }
            Text(title).font(.sarrio(18, .bold)).foregroundStyle(.white).multilineTextAlignment(.center)
            Text(text).font(.sarrio(14)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if settings, let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Abrir Ajustes", destination: url)
                    .font(.sarrio(15, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.72))
    }
}

// MARK: - Cámara

/// La imagen de la cámara de la sesión de ARKit.
private struct ARCameraView: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.scene = SCNScene()
        view.automaticallyUpdatesLighting = false
        view.rendersCameraGrain = false
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

// MARK: - Crestas y nombres

/// Lo que se pinta sobre la cámara en cada fotograma: las crestas (más marcadas cuanto más cerca),
/// la línea de las montañas que ha encontrado la calibración automática, y los nombres de los picos
/// con su línea hasta la cima.
private struct PeakFinderOverlay: View {
    let model: PeakFinderModel
    let climbed: Set<Int64>

    var body: some View {
        TimelineView(.animation) { _ in
            let scene = PeakFinderScene(model: model, climbed: climbed)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in scene.draw(in: &context) }
                ForEach(scene.labels) { label in
                    Button { model.selected = label.sighted } label: {
                        PeakFinderLabel(sighted: label.sighted, climbed: label.climbed)
                    }
                    .buttonStyle(.plain)
                    .position(x: label.x, y: label.y)
                }
            }
        }
    }
}

/// Un nombre: el pico, su altitud y su distancia; con la bandera si ya lo has subido.
private struct PeakFinderLabel: View {
    let sighted: Panorama.SightedPeak
    let climbed: Bool

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 4) {
                if climbed {
                    Image(systemName: "flag.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.Colors.accent)
                }
                Text(sighted.peak.displayName).font(.sarrio(14, .semibold)).foregroundStyle(.white)
            }
            Text(PeakFinderScene.detail(sighted)).font(.sarrio(11, .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
        }
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        .accessibilityLabel("\(sighted.peak.displayName), \(PeakFinderScene.detail(sighted))")
    }
}

/// Las cuentas de un fotograma: qué crestas y picos caen en la pantalla y dónde.
private struct PeakFinderScene: Sendable {
    struct Label: Identifiable, Sendable {
        let sighted: Panorama.SightedPeak
        let climbed: Bool
        let x: Double
        let y: Double
        let anchor: CGPoint
        var id: Int64 { sighted.id }
    }

    private var ridges: [(path: Path, distance: Double)] = []
    private var detected = Path()
    private(set) var labels: [Label] = []
    private let accent = Theme.Colors.accent

    @MainActor
    init(model: PeakFinderModel, climbed: Set<Int64>) {
        guard let panorama = model.panorama, let projection = model.projection, model.phase == .ready else { return }
        let heading = model.heading, pitch = model.pitch
        // Solo lo que cae cerca del campo de visión
        guard let center = PeakFinderGeometry.direction(at: CGPoint(x: projection.size.width / 2, y: projection.size.height / 2),
                                                         projection: projection) else { return }
        let halfWidth = Double(projection.size.width) / 2 / max(1, projection.pointsPerDegree)
        let window = min(179, hypot(halfWidth, Double(projection.size.height) / 2 / max(1, projection.pointsPerDegree)) + 4)
        func inView(_ worldAzimuth: Double) -> Bool { abs(Sight.azimuthDifference(center.azimuth, worldAzimuth)) <= window }

        for ridge in panorama.ridges {
            var path = Path()
            var drawing = false
            var total = 0.0
            for point in ridge {
                let azimuth = point.azimuth + heading
                guard inView(azimuth),
                      let p = PeakFinderGeometry.screenPoint(azimuth: azimuth, elevation: point.elevation + pitch, projection: projection) else {
                    drawing = false
                    continue
                }
                if drawing { path.addLine(to: p) } else { path.move(to: p) }
                drawing = true
                total += point.distance
            }
            if !path.isEmpty { ridges.append((path, total / Double(max(1, ridge.count)))) }
        }
        // De lejos a cerca: las cercanas, encima
        ridges.sort { $0.distance > $1.distance }

        if model.calibration == .automatic, model.detectedLine.count > 1 {
            detected.move(to: model.detectedLine[0])
            for p in model.detectedLine.dropFirst() { detected.addLine(to: p) }
        }

        // Los nombres: los picos más destacados (y los tuyos) que quepan sin pisarse
        var candidates: [LabelLayout.Candidate] = []
        var byId: [Int64: (Panorama.SightedPeak, CGPoint)] = [:]
        for sighted in panorama.peaks {
            let azimuth = sighted.azimuth + heading
            guard inView(azimuth),
                  let p = PeakFinderGeometry.screenPoint(azimuth: azimuth, elevation: sighted.elevation + pitch, projection: projection) else { continue }
            let mine = climbed.contains(sighted.id)
            let width = Double(max(sighted.peak.displayName.count * 8, Self.detail(sighted).count * 6)) + (mine ? 30 : 16)
            candidates.append(LabelLayout.Candidate(id: sighted.id, x: p.x, y: p.y, width: width, height: 40,
                                                    priority: PanoramaBuilder.score(sighted) + (mine ? 600 : 0)))
            byId[sighted.id] = (sighted, p)
        }
        let placed = LabelLayout.place(candidates, width: projection.size.width, height: projection.size.height, top: 110)
        labels = placed.compactMap { placement in
            guard let (sighted, anchor) = byId[placement.id] else { return nil }
            return Label(sighted: sighted, climbed: climbed.contains(sighted.id), x: placement.x, y: placement.y, anchor: anchor)
        }
    }

    func draw(in context: inout GraphicsContext) {
        for ridge in ridges {
            // Más gruesas y claras cuanto más cerca (profundidad)
            let near = max(0, min(1, 1 - ridge.distance / 60_000))
            let width = 0.8 + 1.4 * near
            context.stroke(ridge.path, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: width + 1.6, lineCap: .round, lineJoin: .round))
            context.stroke(ridge.path, with: .color(.white.opacity(0.35 + 0.55 * near)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        if !detected.isEmpty {
            context.stroke(detected, with: .color(accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3, 4]))
        }
        for label in labels {
            // Línea desde la etiqueta hasta la cima y un punto en la cima
            var line = Path()
            line.move(to: CGPoint(x: label.x, y: label.y + 20))
            line.addLine(to: label.anchor)
            context.stroke(line, with: .color(.white.opacity(0.8)), lineWidth: 1)
            let dot = CGRect(x: label.anchor.x - 3.5, y: label.anchor.y - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: dot), with: .color(.white))
            context.stroke(Path(ellipseIn: dot), with: .color(label.climbed ? accent : .black.opacity(0.4)), lineWidth: 1.5)
        }
    }

    /// «3404 m · 12,4 km».
    static func detail(_ sighted: Panorama.SightedPeak) -> String {
        let km = (sighted.distance / 1000).formatted(.number.precision(.fractionLength(sighted.distance < 10_000 ? 1 : 0)))
        let ele = sighted.peak.ele.map { "\($0.groupedInteger) m · " } ?? ""
        return "\(ele)\(km) km"
    }
}
