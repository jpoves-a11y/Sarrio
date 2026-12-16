import ARKit
import SarrioKit
import SceneKit
import SwiftUI

/// «Picos a la vista»: apuntas con la cámara a las montañas y Sarrio dibuja sus crestas y pone el
/// nombre a los picos que tienes delante (con tu bandera si ya los has subido): los más importantes y,
/// con zoom, también los pequeños. Al tocar uno, su vuelo en 3D y sus cifras. Arriba, tu altitud. La
/// calibración, automática (con el paisaje que ve la cámara) o a mano (arrastrando). Manteniendo
/// pulsado el texto de estado se guarda una captura de calibración para afinarla.
struct PeakFinderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(LibraryStore.self) private var library
    @State private var model: PeakFinderModel?
    @State private var dragStart: (heading: Double, pitch: Double)?
    @State private var zoomStart: Double?
    @State private var capture: CaptureFile?
    @State private var capturing = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                // Zoom: la imagen se amplía desde el centro (y lo pintado encima, con ella)
                ARCameraView(session: model.session)
                    .scaleEffect(model.zoom)
                    .clipped()
                    .ignoresSafeArea()
                GeometryReader { geo in
                    PeakFinderOverlay(model: model)
                        .onAppear { model.viewport = geo.size }
                        .onChange(of: geo.size) { _, size in model.viewport = size }
                        .contentShape(Rectangle())
                        // Arrastrar: ajuste a mano. Pellizcar: zoom
                        .gesture(DragGesture(minimumDistance: 8)
                            .onChanged { value in
                                if dragStart == nil { dragStart = (model.heading, model.pitch) }
                                if let dragStart { model.adjust(from: dragStart, translation: value.translation) }
                            }
                            .onEnded { _ in
                                dragStart = nil
                                model.endAdjust()
                            })
                        .simultaneousGesture(MagnifyGesture()
                            .onChanged { value in
                                if zoomStart == nil { zoomStart = model.zoom }
                                model.setZoom((zoomStart ?? 1) * value.magnification)
                            }
                            .onEnded { _ in zoomStart = nil })
                }
                .ignoresSafeArea()
                .opacity(model.phase == .ready ? 1 : 0)
                .animation(.easeOut(duration: 0.4), value: model.phase == .ready)

                chrome(model)
                cover(model)
            }
        }
        .statusBarHidden()
        .task {
            let model = PeakFinderModel(peakStore: peakPackStore)
            model.climbed = Set(library.peakGroups.map(\.id))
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
            ZStack(alignment: .top) {
                if model.phase == .ready {
                    CompassTape(heading: model.frame.facing)
                        .frame(width: 210, height: 46)
                        .transition(.opacity)
                }
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                    .accessibilityLabel("Cerrar")
                    Spacer()
                    if let altitude = model.altitude, model.phase == .ready {
                        AltitudeChip(altitude: altitude, onSummit: model.summitName != nil)
                            .transition(.opacity)
                    }
                }
            }
            if let panorama = model.panorama, model.phase == .ready {
                if !panorama.hasTerrain {
                    notice("Sin el relieve de esta zona: algunos picos pueden estar tapados")
                } else if panorama.peaks.isEmpty {
                    notice("No hay picos con nombre a la vista desde aquí")
                }
            }
            Spacer()
            if model.phase == .ready {
                controls(model).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
        .animation(Theme.Motion.spring, value: model.phase == .ready)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.sarrio(12, .medium))
            .foregroundStyle(.white.opacity(0.9))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
    }

    /// Abajo: cómo se encaja (automático o manual), el zoom y volver a empezar el ajuste. Una sola
    /// barra que flota sobre la imagen.
    private func controls(_ model: PeakFinderModel) -> some View {
        VStack(spacing: 10) {
            Text(status(model).uppercased())
                .font(.sarrio(10, .semibold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                // Discreto: manteniéndolo pulsado se guarda una captura de calibración y se comparte
                .onLongPressGesture(minimumDuration: 0.8) {
                    Task { await saveCapture(model) }
                }
                .accessibilityAction(named: "Guardar una captura de calibración") {
                    Task { await saveCapture(model) }
                }
            HStack(spacing: 0) {
                ForEach(PeakFinderModel.Calibration.allCases) { mode in
                    Button {
                        withAnimation(Theme.Motion.spring) { model.calibration = mode }
                    } label: {
                        VStack(spacing: 5) {
                            Text(mode.title)
                                .font(.sarrio(14, .semibold))
                                .foregroundStyle(model.calibration == mode ? .white : .white.opacity(0.55))
                            Rectangle()
                                .fill(model.calibration == mode ? Theme.Colors.accent : .clear)
                                .frame(width: 22, height: 2)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Rectangle().fill(.white.opacity(0.2)).frame(width: 0.5, height: 26)
                // Zoom: 1× → 2× → 4× (con los dedos, cualquiera hasta 5×)
                Button { withAnimation(Theme.Motion.spring) { model.nextZoom() } } label: {
                    Text(zoomText(model.zoom))
                        .font(.sarrio(14, .semibold).monospacedDigit())
                        .foregroundStyle(model.zoom > 1.05 ? Theme.Colors.accent : .white)
                        .frame(width: 58, height: 32)
                        .contentTransition(.numericText(value: model.zoom))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(zoomText(model.zoom))")
                Button { withAnimation(Theme.Motion.spring) { model.resetCalibration() } } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Restablecer el ajuste")
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .environment(\.colorScheme, .dark)
            .elevation(.medium)
        }
        .sensoryFeedback(.selection, trigger: model.calibration)
        .sensoryFeedback(.selection, trigger: model.zoom) { old, new in abs(old - new) > 0.4 }
        .sensoryFeedback(.success, trigger: model.autoState) { _, new in new == .locked }
        // Al llegar al tope del ajuste, un toque seco
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.8), trigger: model.pinned) { _, new in new }
        .sensoryFeedback(.success, trigger: capture?.url)
        .sheet(item: $capture) { file in
            ShareSheet(url: file.url).ignoresSafeArea()
        }
    }

    private func saveCapture(_ model: PeakFinderModel) async {
        guard !capturing else { return }
        capturing = true
        defer { capturing = false }
        if let url = await model.captureCalibration() { capture = CaptureFile(url: url) }
    }

    private func zoomText(_ zoom: Double) -> String {
        zoom.formatted(.number.precision(.fractionLength(zoom.rounded() == zoom ? 0 : 1))) + "×"
    }

    private func status(_ model: PeakFinderModel) -> String {
        switch model.calibration {
        case .manual:
            // El tope: lo que se desvía la brújula ahora
            return "Arrastra para encajar las crestas (±\(Int(model.headingLimit))°)"
        case .automatic:
            switch model.autoState {
            case .searching: return "Buscando la línea de las montañas"
            case .locked: return "Encajado con las montañas"
            case .flat: return "Horizonte plano: apunta a los picos"
            case .unclear: return "Horizonte poco claro: prueba el ajuste manual"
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
            message(title: "Buscando dónde estás", text: "Con el cielo despejado el GPS tarda unos segundos.", progress: nil)
        case .loading(let fraction):
            message(title: "Preparando las montañas de alrededor",
                    text: "Se guardan en el iPhone: la próxima vez, aquí, sin conexión.", progress: fraction)
        case .denied(let text):
            message(title: "Falta un permiso", text: text, progress: nil, settings: true)
        case .unsupported:
            message(title: "Este iPhone no puede", text: "«Picos a la vista» necesita un iPhone con ARKit.", progress: nil)
        }
    }

    private func message(title: String, text: String, progress: Double?, settings: Bool = false) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            if let progress {
                ProgressRing(fraction: progress).frame(width: 46, height: 46)
            } else {
                PeakLensIcon(lineWidth: 1.4)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Theme.Colors.accent)
            }
            Text(title).font(.sarrio(18, .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
            Text(text).font(.sarrio(14)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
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
        .background(.black.opacity(0.78))
        .transition(.opacity)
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
        view.rendersMotionBlur = false
        view.preferredFramesPerSecond = 60
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

// MARK: - Crestas y nombres

/// Lo que se pinta sobre la cámara (`PeakFinderModel.frame`, que cambia en cada refresco): las
/// crestas de delante, finas y más marcadas cuanto más cerca; encima, el horizonte, una sola línea
/// continua y clara, de tramos rectos con las cimas en punta; el borde que ve la cámara cuando la
/// calibración automática encaja; y los nombres de los picos con su línea hasta la cima.
private struct PeakFinderOverlay: View {
    let model: PeakFinderModel

    var body: some View {
        let frame = model.frame
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in Self.draw(frame, in: &context) }
                .allowsHitTesting(false)
            ForEach(frame.labels) { label in
                Button { model.selected = label.sighted } label: {
                    PeakFinderLabel(sighted: label.sighted, climbed: label.climbed)
                }
                .buttonStyle(.plain)
                .opacity(label.alpha)
                .allowsHitTesting(label.alpha > 0.5)
                .position(x: label.x, y: label.y)
            }
        }
    }

    nonisolated private static func draw(_ frame: PeakFinderFrame, in context: inout GraphicsContext) {
        // Líneas técnicas: tramos rectos con sus esquinas (uniones en ángulo, puntas planas) y un filo
        // oscuro fino debajo para leerlas sobre la nieve
        func technical(_ width: Double) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 3) }
        // Las crestas de delante (vienen de lejos a cerca): lejos, finas y tenues; cerca, algo más
        for ridge in frame.ridges {
            let width = 0.7 + 0.3 * ridge.nearness
            context.stroke(ridge.path, with: .color(.black.opacity(0.16 + 0.1 * ridge.nearness)), style: technical(width + 1))
            context.stroke(ridge.path, with: .color(.white.opacity(0.3 + 0.35 * ridge.nearness)), style: technical(width))
        }
        // El horizonte, la línea de arriba, encima de todas
        if let skyline = frame.skyline {
            context.stroke(skyline, with: .color(.black.opacity(0.3)), style: technical(2.4))
            context.stroke(skyline, with: .color(.white.opacity(0.95)), style: technical(1.4))
        }
        // El borde que ve la cámara cuando encaja: un hilo fino del color de acento
        if let detected = frame.detected {
            context.stroke(detected, with: .color(Theme.Colors.accent.opacity(0.6)), style: technical(1))
        }
        for label in frame.labels {
            // Línea fina desde el nombre hasta la cima, y un punto en la cima
            var line = Path()
            line.move(to: CGPoint(x: label.x, y: label.y + 19))
            line.addLine(to: CGPoint(x: label.anchor.x, y: label.anchor.y - 4))
            context.stroke(line, with: .color(.black.opacity(0.35 * label.alpha)), lineWidth: 2.2)
            context.stroke(line, with: .color(.white.opacity(0.85 * label.alpha)), lineWidth: 0.9)
            let dot = CGRect(x: label.anchor.x - 3.5, y: label.anchor.y - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: dot.insetBy(dx: -1.2, dy: -1.2)), with: .color(.black.opacity(0.3 * label.alpha)))
            context.fill(Path(ellipseIn: dot), with: .color((label.climbed ? Theme.Colors.accent : .white).opacity(label.alpha)))
        }
    }
}

/// Un nombre, sin caja: el pico y, debajo, su altitud y su distancia; la bandera si ya lo has subido.
private struct PeakFinderLabel: View {
    let sighted: Panorama.SightedPeak
    let climbed: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if climbed {
                    Image(systemName: "flag.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.Colors.accent)
                }
                Text(sighted.peak.displayName).font(.sarrio(15, .semibold)).foregroundStyle(.white)
            }
            Text(PeakFinderFrame.detail(sighted))
                .font(.sarrio(11, .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.82))
        }
        .fixedSize()
        .shadow(color: .black.opacity(0.8), radius: 1.2, y: 0.5)
        .shadow(color: .black.opacity(0.45), radius: 6)
        .frame(minWidth: 44, minHeight: 36)
        .contentShape(Rectangle())
        .accessibilityLabel("\(sighted.peak.displayName), \(PeakFinderFrame.detail(sighted))")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Altitud

/// Arriba a la derecha (simétrico a la X): tu altitud; en una cima, la oficial.
private struct AltitudeChip: View {
    let altitude: Double
    let onSummit: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(onSummit ? "CIMA" : "ALTITUD")
                .font(.sarrio(8.5, .semibold))
                .tracking(1.1)
                .foregroundStyle(.white.opacity(0.7))
            Text("\(altitude.groupedInteger) m")
                .font(.sarrio(14, .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText(value: altitude))
        }
        .padding(.horizontal, 9)
        .frame(height: 38)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
        .environment(\.colorScheme, .dark)
        .animation(Theme.Motion.spring, value: altitude)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(onSummit ? "En una cima de \(altitude.groupedInteger) metros" : "Altitud \(altitude.groupedInteger) metros")
    }
}

// MARK: - Capturas

private struct CaptureFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// La hoja de Compartir de iOS con un archivo, abierta sin tener que tocar nada más.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Brújula

/// La brújula de arriba: una cinta con los grados que corre bajo una marca fija (el rumbo al que
/// apunta la cámara), con los puntos cardinales y el rumbo exacto debajo.
private struct CompassTape: View {
    let heading: Double
    /// Puntos por grado de la cinta.
    private let scale: Double = 3

    var body: some View {
        VStack(spacing: 2) {
            Canvas { context, size in
                let mid = size.width / 2
                let span = Int(mid / scale) + 2
                let base = Int(heading.rounded(.down))
                for offset in -span...span {
                    let degree = base + offset
                    guard degree % 5 == 0 else { continue }
                    let x = mid + (Double(degree) - heading) * scale
                    let normalized = ((degree % 360) + 360) % 360
                    let major = normalized % 15 == 0
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: 0))
                    tick.addLine(to: CGPoint(x: x, y: major ? 8 : 4))
                    context.stroke(tick, with: .color(.white.opacity(major ? 0.9 : 0.45)), lineWidth: 1)
                    if normalized % 45 == 0 {
                        let name = Sight.cardinal(Double(normalized))
                        let text = Text(name).font(.sarrio(11, .semibold)).foregroundStyle(normalized == 0 ? Theme.Colors.accent : .white)
                        context.draw(text, at: CGPoint(x: x, y: 17))
                    } else if major {
                        context.draw(Text("\(normalized)").font(.sarrio(9, .medium)).foregroundStyle(.white.opacity(0.7)), at: CGPoint(x: x, y: 17))
                    }
                }
                // La marca fija del centro
                var caret = Path()
                caret.move(to: CGPoint(x: mid - 4, y: 0))
                caret.addLine(to: CGPoint(x: mid + 4, y: 0))
                caret.addLine(to: CGPoint(x: mid, y: 5))
                caret.closeSubpath()
                context.fill(caret, with: .color(Theme.Colors.accent))
            }
            .frame(height: 24)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            Text("\(Int(heading.rounded()) % 360)°")
                .font(.sarrio(13, .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rumbo \(Sight.cardinal(heading)) \(Int(heading.rounded()) % 360) grados")
    }
}

// MARK: - Icono

/// El icono de «Picos a la vista»: una lupa con montes dentro de la lente, en línea fina.
struct PeakLensIcon: View {
    var lineWidth: CGFloat = 1.5

    var body: some View {
        Canvas { context, size in
            let w = min(size.width, size.height)
            let lens = CGRect(x: w * 0.06, y: w * 0.06, width: w * 0.64, height: w * 0.64)
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            context.stroke(Path(ellipseIn: lens), with: .foreground, style: style)
            // El mango, algo más grueso
            var handle = Path()
            let r = lens.width / 2, c = CGPoint(x: lens.midX, y: lens.midY)
            handle.move(to: CGPoint(x: c.x + r * 0.72, y: c.y + r * 0.72))
            handle.addLine(to: CGPoint(x: w * 0.94, y: w * 0.94))
            context.stroke(handle, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 1.7, lineCap: .round))
            // Dos montes dentro de la lente (recortados al cristal)
            context.clip(to: Path(ellipseIn: lens.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5)))
            var mountains = Path()
            let baseline = lens.minY + lens.height * 0.78
            mountains.move(to: CGPoint(x: lens.minX - 1, y: baseline))
            mountains.addLine(to: CGPoint(x: lens.minX + lens.width * 0.38, y: lens.minY + lens.height * 0.3))
            mountains.addLine(to: CGPoint(x: lens.minX + lens.width * 0.56, y: lens.minY + lens.height * 0.52))
            mountains.addLine(to: CGPoint(x: lens.minX + lens.width * 0.72, y: lens.minY + lens.height * 0.4))
            mountains.addLine(to: CGPoint(x: lens.maxX + 1, y: baseline))
            context.stroke(mountains, with: .foreground, style: style)
        }
        .accessibilityHidden(true)
    }
}
