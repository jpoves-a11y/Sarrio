import CoreLocation
import MapboxMaps
import SarrioKit
import SwiftUI
import UIKit

/// Los dos mapas de la navegación: satélite 3D (como el resto de la app) y Outdoors (senderos y
/// curvas de nivel). Los dos se pueden descargar para usarlos sin conexión.
enum NavigationMapStyle: String, CaseIterable {
    case satellite, outdoors

    var uri: StyleURI { self == .satellite ? .standardSatellite : .outdoors }
    /// El aspecto de `MapDecor` que le corresponde (relieve, sombreado y atmósfera).
    var look: MapLook { self == .satellite ? .satellite : .topo }
    /// El de Ajustes del mapa: topográfico → senderos; satélite o relieve → satélite.
    static var preferred: NavigationMapStyle { MapLook.current == .topo ? .outdoors : .satellite }
    var title: String { self == .satellite ? "Satélite" : "Senderos" }
    var icon: String { self == .satellite ? "globe.europe.africa" : "map" }
    var next: NavigationMapStyle { self == .satellite ? .outdoors : .satellite }
}

/// El mapa mientras sigues una ruta: en relieve 3D, inclinado y siguiendo tu rumbo, con lo que queda
/// de ruta en el color de acento, lo hecho atenuado, las banderas de las cimas y tu posición.
/// Si mueves el mapa con el dedo deja de seguirte; `recenterToken` lo vuelve a centrar en ti.
struct NavigationMapView: UIViewRepresentable {
    var points: [TrackPoint]
    var peaks: [PeakRef]
    /// Metros hechos a lo largo de la ruta.
    var distanceDone: Double
    var snapped: GeoPoint?
    var style: NavigationMapStyle
    var recenterToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(points: points) }

    func makeUIView(context: Context) -> MapView {
        let mapView = ReplayScene.makeMapView(frame: .zero)
        ReplayScene.setInteractive(true, on: mapView)
        mapView.location.options.puckType = .puck2D(.makeDefault(showBearing: true))
        mapView.location.options.puckBearing = .course
        mapView.location.options.puckBearingEnabled = true
        context.coordinator.install(on: mapView, style: style, peaks: peaks)
        if let first = points.first {
            mapView.mapboxMap.setCamera(to: CameraOptions(
                center: CLLocationCoordinate2D(latitude: first.latitude, longitude: first.longitude),
                zoom: 14, pitch: 55
            ))
        }
        context.coordinator.follow()
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.style != style { coordinator.install(on: mapView, style: style, peaks: peaks) }
        coordinator.update(distanceDone: distanceDone, snapped: snapped)
        if coordinator.recenterToken != recenterToken {
            coordinator.recenterToken = recenterToken
            coordinator.follow()
        }
    }

    @MainActor
    final class Coordinator {
        private static let doneSource = "nav-done"
        private static let todoSource = "nav-todo"
        private static let doneLayer = "nav-done-line"
        private static let todoCasing = "nav-todo-casing"
        private static let todoLayer = "nav-todo-line"

        private let coordinates: [CLLocationCoordinate2D]
        private let cumulative: [Double]
        private weak var mapView: MapView?
        private(set) var style: NavigationMapStyle?
        var recenterToken = 0
        private var distanceDone = 0.0
        private var snapped: GeoPoint?
        private var lastDrawn = -1.0

        init(points: [TrackPoint]) {
            coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            var c = [0.0]
            for i in points.indices.dropFirst() { c.append(c[i - 1] + Geo.distance(points[i - 1], points[i])) }
            cumulative = c
        }

        func install(on mapView: MapView, style: NavigationMapStyle, peaks: [PeakRef]) {
            self.mapView = mapView
            self.style = style
            lastDrawn = -1
            mapView.viewAnnotations.removeAll()
            mapView.mapboxMap.loadStyle(style.uri) { [weak self, weak mapView] _ in
                MainActor.assumeIsolated {
                    guard let self, let mapView, self.mapView === mapView else { return }
                    let map = mapView.mapboxMap!
                    MapDecor.prepare(map, look: style.look, detail: true)
                    self.addRoute(to: map)
                    for peak in peaks {
                        let flag = SummitFlagView(name: peak.displayName, elevation: peak.ele, planted: true)
                        mapView.viewAnnotations.add(flag.annotation(at: CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon)))
                    }
                }
            }
        }

        /// Centra el mapa en ti y lo gira con tu rumbo, inclinado.
        func follow() {
            guard let mapView else { return }
            let state = mapView.viewport.makeFollowPuckViewportState(options: FollowPuckViewportStateOptions(
                padding: UIEdgeInsets(top: 220, left: 0, bottom: 120, right: 0),
                zoom: 15.3,
                bearing: .course,
                pitch: 58
            ))
            mapView.viewport.transition(to: state, transition: mapView.viewport.makeDefaultViewportTransition())
        }

        func update(distanceDone: Double, snapped: GeoPoint?) {
            self.distanceDone = distanceDone
            self.snapped = snapped
            // Redibujar cada 10 m como mucho
            guard abs(distanceDone - lastDrawn) >= 10, let map = mapView?.mapboxMap, map.isStyleLoaded,
                  map.sourceExists(withId: Self.todoSource) else { return }
            lastDrawn = distanceDone
            let (done, todo) = split()
            map.updateGeoJSONSource(withId: Self.doneSource, geoJSON: .geometry(.lineString(LineString(done))))
            map.updateGeoJSONSource(withId: Self.todoSource, geoJSON: .geometry(.lineString(LineString(todo))))
        }

        /// La ruta partida en lo hecho y lo que queda, por tu posición sobre ella.
        private func split() -> (done: [CLLocationCoordinate2D], todo: [CLLocationCoordinate2D]) {
            guard coordinates.count >= 2 else { return ([], coordinates) }
            let index = cumulative.lastIndex { $0 <= distanceDone } ?? 0
            let cut = snapped.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } ?? coordinates[index]
            let done = Array(coordinates[...index]) + [cut]
            let todo = [cut] + Array(coordinates[min(index + 1, coordinates.count - 1)...])
            return (done.count >= 2 ? done : [cut, cut], todo.count >= 2 ? todo : [cut, cut])
        }

        private func addRoute(to map: MapboxMap) {
            let (done, todo) = split()
            for (id, line) in [(Self.doneSource, done), (Self.todoSource, todo)] {
                var source = GeoJSONSource(id: id)
                source.data = .geometry(.lineString(LineString(line)))
                try? map.addSource(source)
            }
            let accent = UIColor(named: "AccentColor") ?? .systemOrange
            var doneLine = LineLayer(id: Self.doneLayer, source: Self.doneSource)
            doneLine.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.6)))
            doneLine.lineWidth = .constant(4)
            doneLine.lineCap = .constant(.round)
            doneLine.lineJoin = .constant(.round)
            doneLine.lineEmissiveStrength = .constant(1)
            try? map.addLayer(doneLine)
            var casing = LineLayer(id: Self.todoCasing, source: Self.todoSource)
            casing.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.95)))
            casing.lineWidth = .constant(8)
            casing.lineCap = .constant(.round)
            casing.lineJoin = .constant(.round)
            casing.lineEmissiveStrength = .constant(1)
            try? map.addLayer(casing)
            var line = LineLayer(id: Self.todoLayer, source: Self.todoSource)
            line.lineColor = .constant(StyleColor(accent))
            line.lineWidth = .constant(5)
            line.lineCap = .constant(.round)
            line.lineJoin = .constant(.round)
            line.lineEmissiveStrength = .constant(1)
            try? map.addLayer(line)
            lastDrawn = distanceDone
        }
    }
}
