import CoreLocation
import MapboxMaps
import SarrioKit
import SwiftUI
import UIKit

/// El mapa del planificador: en 3D con el mapa de Ajustes del mapa, las banderas de los picos de la
/// zona (las elegidas, en el color de acento), la salida y la ruta trazada. Tocar el mapa pone la
/// salida; tocar una bandera añade o quita esa cima.
struct PlannerMapView: UIViewRepresentable {
    var initialCenter: CLLocationCoordinate2D
    var peaks: [Peak]
    var selected: [Int64]
    var start: CLLocationCoordinate2D?
    var route: [CLLocationCoordinate2D]
    /// Al cambiar, el mapa encuadra la ruta (o va a `focus`).
    var fitToken: Int
    var focus: CLLocationCoordinate2D?
    var onTapMap: (CLLocationCoordinate2D) -> Void
    var onTapPeak: (Peak) -> Void
    /// El centro del mapa al pararse (para cargar los picos de la zona).
    var onIdle: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MapView {
        let mapView = ReplayScene.makeMapView(frame: .zero)
        ReplayScene.setInteractive(true, on: mapView)
        mapView.mapboxMap.setCamera(to: CameraOptions(center: initialCenter, zoom: 12.6, bearing: 0, pitch: 48))
        context.coordinator.parent = self
        context.coordinator.attach(to: mapView)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        let coordinator = context.coordinator
        let previousToken = coordinator.parent?.fitToken
        coordinator.parent = self
        coordinator.redraw()
        if previousToken != fitToken { coordinator.fit() }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PlannerMapView?
        private weak var mapView: MapView?
        private var cancelables: [AnyCancelable] = []
        private var styleReady = false
        private var annotationsKey = ""
        private var routeKey = -1
        private var flagPeaks: [ObjectIdentifier: Peak] = [:]
        private var annotations: [ViewAnnotation] = []

        private static let routeSource = "planner-route"
        private static let casingLayer = "planner-route-casing"
        private static let lineLayer = "planner-route-line"

        func attach(to mapView: MapView) {
            self.mapView = mapView
            let look = MapLook.current
            mapView.mapboxMap.loadStyle(look.styleURI) { [weak self, weak mapView] _ in
                MainActor.assumeIsolated {
                    guard let self, let mapView, let map = mapView.mapboxMap else { return }
                    MapDecor.prepare(map, look: look, detail: true)
                    self.styleReady = true
                    self.routeKey = -1
                    self.redraw()
                }
            }
            cancelables.append(mapView.gestures.onMapTap.observe { [weak self] context in
                MainActor.assumeIsolated { self?.parent?.onTapMap(context.coordinate) }
            })
            cancelables.append(mapView.mapboxMap.onMapIdle.observe { [weak self, weak mapView] _ in
                MainActor.assumeIsolated {
                    guard let self, let mapView else { return }
                    self.parent?.onIdle(mapView.mapboxMap.cameraState.center)
                }
            })
        }

        func redraw() {
            guard let parent, let mapView else { return }
            // Banderas y salida: solo si ha cambiado algo
            let key = "\(parent.peaks.map(\.id))|\(parent.selected)|\(parent.start.map { "\($0.latitude),\($0.longitude)" } ?? "")"
            if key != annotationsKey {
                annotationsKey = key
                for annotation in annotations { annotation.remove() }
                annotations = []
                flagPeaks = [:]
                let accent = UIColor(named: "AccentColor") ?? .systemOrange
                for peak in parent.peaks {
                    let isSelected = parent.selected.contains(peak.id)
                    let flag = SummitFlagView(name: peak.nameEs ?? peak.name, elevation: peak.ele, scale: isSelected ? 1.15 : 0.9,
                                              color: isSelected ? accent : UIColor.white, planted: true)
                    flag.isUserInteractionEnabled = true
                    flag.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(flagTapped(_:))))
                    flagPeaks[ObjectIdentifier(flag)] = peak
                    let annotation = flag.annotation(at: CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon))
                    mapView.viewAnnotations.add(annotation)
                    annotations.append(annotation)
                }
                if let start = parent.start {
                    let annotation = ViewAnnotation(coordinate: start, view: StartMarker())
                    annotation.variableAnchors = [ViewAnnotationAnchorConfig(anchor: .bottom, offsetY: -6)]
                    annotation.allowOverlap = true
                    mapView.viewAnnotations.add(annotation)
                    annotations.append(annotation)
                }
            }
            drawRoute()
        }

        @objc private func flagTapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, let peak = flagPeaks[ObjectIdentifier(view)] else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            parent?.onTapPeak(peak)
        }

        private func drawRoute() {
            guard styleReady, let parent, let map = mapView?.mapboxMap else { return }
            let key = parent.route.count
            guard key != routeKey else { return }
            routeKey = key
            for layer in [Self.lineLayer, Self.casingLayer] where map.layerExists(withId: layer) { try? map.removeLayer(withId: layer) }
            if map.sourceExists(withId: Self.routeSource) { try? map.removeSource(withId: Self.routeSource) }
            guard parent.route.count >= 2 else { return }
            var source = GeoJSONSource(id: Self.routeSource)
            source.data = .geometry(.lineString(LineString(parent.route)))
            try? map.addSource(source)
            var casing = LineLayer(id: Self.casingLayer, source: Self.routeSource)
            casing.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.95)))
            casing.lineWidth = .constant(8)
            casing.lineCap = .constant(.round)
            casing.lineJoin = .constant(.round)
            casing.lineEmissiveStrength = .constant(1)
            try? map.addLayer(casing)
            var line = LineLayer(id: Self.lineLayer, source: Self.routeSource)
            line.lineColor = .constant(StyleColor(UIColor(named: "AccentColor") ?? .systemOrange))
            line.lineWidth = .constant(5)
            line.lineCap = .constant(.round)
            line.lineJoin = .constant(.round)
            line.lineEmissiveStrength = .constant(1)
            try? map.addLayer(line)
        }

        /// Encuadra la ruta; sin ruta, va al punto pedido.
        func fit() {
            guard let parent, let mapView else { return }
            if parent.route.count >= 2, let camera = try? mapView.mapboxMap.camera(
                for: parent.route, camera: CameraOptions(bearing: 0, pitch: 48),
                coordinatesPadding: UIEdgeInsets(top: 120, left: 40, bottom: 360, right: 40), maxZoom: 15, offset: nil
            ) {
                mapView.camera.ease(to: camera, duration: 1.2)
            } else if let focus = parent.focus {
                mapView.camera.ease(to: CameraOptions(center: focus, zoom: 13.2, pitch: 48), duration: 1.2)
            }
        }
    }
}

/// La salida en el mapa: un punto de acento con borde blanco y «Salida».
private final class StartMarker: UIView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 64, height: 40))
        let dot = UIView(frame: CGRect(x: 25, y: 26, width: 14, height: 14))
        dot.backgroundColor = UIColor(named: "AccentColor") ?? .systemOrange
        dot.layer.cornerRadius = 7
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 3
        dot.layer.shadowOpacity = 0.3
        dot.layer.shadowRadius = 3
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(dot)
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 64, height: 22))
        label.text = "Salida"
        label.textAlignment = .center
        label.font = UIFont.sarrio(12, .semibold)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        label.layer.cornerRadius = 4
        label.clipsToBounds = true
        addSubview(label)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
