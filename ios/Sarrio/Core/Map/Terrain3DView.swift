import CoreLocation
@_spi(Experimental) import MapboxMaps
import SarrioKit
import SwiftUI
import UIKit

/// Relieve 3D real (el mapa elegido en Ajustes del mapa, con terreno) con la ruta y las cumbres encima.
///
/// Nunca se ve a medio cargar: tras una cortina, el mapa carga en detalle la vista desde cuatro
/// ángulos de la órbita (como el replay, con `MapLoadState`) y solo entonces aparece y gira.
///
/// - `orbit`: la cámara gira despacio alrededor del centro con el giro lento del replay de KM2
///   (desde parado hasta 5°/s en 3 s); se detiene al tocar el mapa.
/// - `interactive`: permite girar, inclinar y hacer zoom con los dedos.
struct Terrain3DView: UIViewRepresentable {
    var center: CLLocationCoordinate2D
    var distance: CLLocationDistance = 2_800
    var segments: [[CLLocationCoordinate2D]] = []
    var summits: [PeakRef] = []
    var orbit = true
    var interactive = true
    var pitch: Double = 62
    /// Sin animación (el feed): las banderillas ya clavadas y la ruta entera, sin que caigan.
    var animated = true
    /// Encuadrar estos puntos (la ruta entera) en lugar de `center`/`distance`: Mapbox ajusta el zoom
    /// al tamaño real del mapa con la inclinación, y el eje largo de la ruta queda en horizontal.
    var fit: [CLLocationCoordinate2D] = []
    /// No clavar las banderas al quitar la cortina: se clavan cuando cambia `plantToken` (la
    /// celebración de cumbres decide el momento). Espera más por cada vista (máxima resolución).
    var holdFlags = false
    var plantToken = 0
    /// Nombre y altitud junto a cada banderilla (en la celebración, no: ya van en grande debajo).
    var flagLabels = true
    /// Pendiente de cada tramo de `segments` (vacío: la ruta en el color de acento).
    var slopes: [[SlopeStop]] = []
    /// Picos de alrededor, con su nombre.
    var surroundings: [Peak] = []
    /// Rumbo desde el que se mira al empezar (en «Picos a la vista», desde donde estás); nil: 20°.
    var heading: Double?
    /// Progreso de carga, 0…1 (1: mapa completo y a la vista).
    var onLoad: ((Double) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MapView {
        let mapView = ReplayScene.makeMapView(frame: .zero, antialiased: true)
        // Dos dedos: orbitar alrededor del punto que tocas
        if interactive { PivotOrbitGesture.install(on: mapView) }
        ReplayScene.setInteractive(interactive, on: mapView)
        context.coordinator.attach(to: mapView, view: self)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ mapView: MapView, coordinator: Coordinator) {
        coordinator.cancelLoading()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var mapView: MapView?
        private var view: Terrain3DView?
        private var link: CADisplayLink?
        private var startTime: CFTimeInterval = 0
        private var baseHeading: Double = 20
        private var drawnKey = ""

        private let loadState = MapLoadState()
        private let cover = TerrainLoadingCover()
        private var revealTask: Task<Void, Never>?
        private var revealed = false
        private var flags: [SummitFlagView] = []
        private var lastPlantToken = 0
        private var drawnSegments = 0
        private var surroundingsKey = ""

        private static let routeSource = "terrain-route"
        private static let casingLayer = "terrain-casing"
        private static let lineLayer = "terrain-line"

        func attach(to mapView: MapView, view: Terrain3DView) {
            self.mapView = mapView
            self.view = view
            loadState.attach(to: mapView)
            // Que las teselas de cerca (las de más detalle) no se pierdan al girar
            mapView.mapboxMap.setTileCacheBudget(size: .tiles(512))
            cover.frame = mapView.bounds
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            mapView.addSubview(cover)
            mapView.mapboxMap.loadStyle(MapLook.current.styleURI) { [weak self] _ in
                MainActor.assumeIsolated { self?.styleLoaded() }
            }
            baseHeading = view.heading ?? 20
            setCamera(heading: baseHeading)
            if view.interactive {
                for recognizer in [UIPanGestureRecognizer(), UIPinchGestureRecognizer(), UIRotationGestureRecognizer()] {
                    recognizer.addTarget(self, action: #selector(userGesture))
                    recognizer.delegate = self
                    recognizer.cancelsTouchesInView = false
                    mapView.addGestureRecognizer(recognizer)
                }
            }
        }

        func update(_ view: Terrain3DView) {
            if view.plantToken != lastPlantToken {
                lastPlantToken = view.plantToken
                plantFlags(start: 0)
            }
            let moved = self.view.map { $0.center.latitude != view.center.latitude || $0.center.longitude != view.center.longitude } ?? true
            self.view = view
            drawOverlays()
            applySurroundings()
            if moved && revealed {
                // Otro pico en la misma vista: vuelve a cargar antes de enseñarlo
                revealed = false
                stop()
                cover.show()
                setCamera(heading: baseHeading)
                prepareAndReveal()
            }
        }

        private func styleLoaded() {
            guard let map = mapView?.mapboxMap else { return }
            // El mapa elegido en Ajustes, con su relieve, sombreado y (si se quiere) curvas y senderos
            MapDecor.prepare(map, detail: true)
            drawnKey = ""
            surroundingsKey = ""
            drawOverlays()
            applySurroundings()
            prepareAndReveal()
        }

        /// Carga en detalle las vistas de la órbita (cuatro rumbos) y luego quita la cortina y gira.
        private func prepareAndReveal() {
            guard let mapView, let view else { return }
            revealTask?.cancel()
            let headings = view.orbit ? [baseHeading + 90, baseHeading + 180, baseHeading + 270, baseHeading] : [baseHeading]
            revealTask = Task { [weak self] in
                let clock = FrameClock(rate: 60)
                clock.start()
                defer { clock.stop() }
                // Que el mapa esté en pantalla
                var waited = 0
                while mapView.window == nil || mapView.bounds.width < 1, waited < 300 {
                    await clock.next()
                    waited += 1
                }
                guard let self else { return }
                let hold = view.holdFlags
                let wait = hold ? 8.0 : 4.0
                if let fitted = self.fittedCamera() {
                    mapView.mapboxMap.setCamera(to: fitted)
                    _ = await self.loadState.settle(clock: clock, maxSeconds: wait, minRefreshes: 3)
                } else {
                    for (i, heading) in headings.enumerated() {
                        if Task.isCancelled { return }
                        self.setCamera(heading: heading)
                        _ = await self.loadState.settle(clock: clock, maxSeconds: wait, minRefreshes: 3)
                        self.view?.onLoad?(min(0.95, Double(i + 1) / Double(headings.count)))
                    }
                }
                if Task.isCancelled { return }
                self.revealed = true
                self.cover.hide()
                self.view?.onLoad?(1)
                // Las banderas caen y se clavan al aparecer el relieve, una tras otra
                if self.view?.animated != false && !hold { self.plantFlags(start: 0.35) }
                if self.view?.orbit == true { self.startOrbit() }
            }
        }

        /// La ruta (borde blanco y línea por pendiente, o de acento) y las cumbres. Cada tramo va en su
        /// propia fuente: el degradado de pendiente recorre la línea de principio a fin.
        private func drawOverlays() {
            guard let view, let mapView, let map = mapView.mapboxMap, map.isStyleLoaded else { return }
            let key = "\(view.segments.map(\.count))-\(view.summits.map(\.id))-\(view.slopes.map(\.count))-\(view.flagLabels)"
            guard key != drawnKey else { return }
            drawnKey = key
            for i in 0..<drawnSegments {
                for layer in ["\(Self.lineLayer)-\(i)", "\(Self.casingLayer)-\(i)"] where map.layerExists(withId: layer) {
                    try? map.removeLayer(withId: layer)
                }
                if map.sourceExists(withId: "\(Self.routeSource)-\(i)") { try? map.removeSource(withId: "\(Self.routeSource)-\(i)") }
            }
            drawnSegments = 0
            mapView.viewAnnotations.removeAll()

            let accent = UIColor(named: "AccentColor") ?? .systemOrange
            for (i, line) in view.segments.enumerated() where line.count >= 2 {
                let source = "\(Self.routeSource)-\(i)"
                var data = GeoJSONSource(id: source)
                data.data = .geometry(.lineString(LineString(line)))
                data.lineMetrics = true
                try? map.addSource(data)
                var casing = LineLayer(id: "\(Self.casingLayer)-\(i)", source: source)
                casing.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.95)))
                casing.lineWidth = .constant(7)
                casing.lineCap = .constant(.round)
                casing.lineJoin = .constant(.round)
                casing.lineEmissiveStrength = .constant(1)
                try? map.addLayer(casing)
                var stroke = LineLayer(id: "\(Self.lineLayer)-\(i)", source: source)
                if i < view.slopes.count, let gradient = MapDecor.slopeGradient(view.slopes[i]) {
                    stroke.lineGradient = .expression(gradient)
                } else {
                    stroke.lineColor = .constant(StyleColor(accent))
                }
                stroke.lineWidth = .constant(4)
                stroke.lineCap = .constant(.round)
                stroke.lineJoin = .constant(.round)
                stroke.lineEmissiveStrength = .constant(1)
                try? map.addLayer(stroke)
                drawnSegments = i + 1
            }
            flags = view.summits.map { peak in
                // Escondidas hasta que el relieve está cargado; entonces caen y se clavan
                let flag = SummitFlagView(name: view.flagLabels ? peak.displayName : nil, elevation: view.flagLabels ? peak.ele : nil,
                                          scale: view.animated ? 1.25 : 1.0, planted: !view.animated)
                mapView.viewAnnotations.add(flag.annotation(at: CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon)))
                if revealed && view.animated && !view.holdFlags { flag.plant(delay: 0.2) }
                return flag
            }
        }

        /// Los nombres de los picos de alrededor (aparte de la ruta: llegan más tarde y no deben
        /// volver a clavar las banderas).
        private func applySurroundings() {
            guard let view, let map = mapView?.mapboxMap, map.isStyleLoaded else { return }
            let key = view.surroundings.map { String($0.id) }.joined(separator: ",")
            guard key != surroundingsKey else { return }
            surroundingsKey = key
            MapDecor.setSurroundingPeaks(view.surroundings, on: map)
        }

        /// Clava las banderas una tras otra (la primera de `summits` antes).
        private func plantFlags(start: Double) {
            for (i, flag) in flags.enumerated() { flag.plant(delay: start + Double(i) * 0.25) }
        }

        /// La ruta entera a la vista: rumbo por su eje largo (en horizontal), algo inclinada y con
        /// margen arriba para las banderillas.
        private func fittedCamera() -> CameraOptions? {
            guard let view, let mapView, view.fit.count >= 2, mapView.bounds.width > 1 else { return nil }
            let bearing = Self.longAxisBearing(view.fit)
            let padding = UIEdgeInsets(top: 36, left: 18, bottom: 18, right: 18)
            return try? mapView.mapboxMap.camera(for: view.fit, camera: CameraOptions(bearing: bearing, pitch: 50),
                                                 coordinatesPadding: padding, maxZoom: 15, offset: nil)
        }

        /// Rumbo de la cámara que deja el eje largo de los puntos en horizontal (dirección principal
        /// por covarianza, en metros locales).
        static func longAxisBearing(_ points: [CLLocationCoordinate2D]) -> Double {
            let lat0 = points.map(\.latitude).reduce(0, +) / Double(points.count)
            let lon0 = points.map(\.longitude).reduce(0, +) / Double(points.count)
            let kx = cos(lat0 * .pi / 180) * 111_320, ky = 110_574.0
            var cxx = 0.0, cyy = 0.0, cxy = 0.0
            for p in points {
                let x = (p.longitude - lon0) * kx, y = (p.latitude - lat0) * ky
                cxx += x * x; cyy += y * y; cxy += x * y
            }
            // Ángulo del eje largo desde el este (antihorario); el rumbo que lo pone horizontal es el opuesto
            let angle = 0.5 * atan2(2 * cxy, cxx - cyy) * 180 / .pi
            return -angle
        }

        private func setCamera(heading: Double) {
            guard let view, let mapView else { return }
            let camera = ReplayCamera(center: GeoPoint(lat: view.center.latitude, lon: view.center.longitude),
                                      distance: view.distance, pitch: view.pitch, heading: heading)
            mapView.mapboxMap.setCamera(to: ReplayScene.cameraOptions(for: camera, viewHeight: max(mapView.bounds.height, 300)))
        }

        private func startOrbit() {
            link?.invalidate()
            startTime = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            // Giro lento: desde parado hasta 5°/s en 3 s (como el final del replay)
            let t = link.targetTimestamp - startTime
            let turned = t < 3 ? 5 * t * t / 6 : 5 * (t - 1.5)
            setCamera(heading: baseHeading + turned)
        }

        @objc private func userGesture(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began, link != nil else { return }
            stop()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        func cancelLoading() {
            revealTask?.cancel()
            stop()
        }

        nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Cortina mientras el relieve carga: degradado oscuro y un indicador discreto; se va con un fundido.
final class TerrainLoadingCover: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let gradient = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        gradient.colors = [UIColor(white: 0.16, alpha: 1).cgColor, UIColor(white: 0.07, alpha: 1).cgColor]
        layer.addSublayer(gradient)
        spinner.color = UIColor.white.withAlphaComponent(0.7)
        spinner.startAnimating()
        addSubview(spinner)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func show() {
        isHidden = false
        alpha = 1
        spinner.startAnimating()
    }

    func hide() {
        UIView.animate(withDuration: 0.6, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 0
        } completion: { _ in
            self.isHidden = true
            self.spinner.stopAnimating()
        }
    }
}

extension TrackPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension PeakRef {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}
