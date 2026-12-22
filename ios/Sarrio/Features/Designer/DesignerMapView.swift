import CoreLocation
import MapboxMaps
import SarrioKit
import SwiftUI
import UIKit

/// El mapa del diseñador: en 3D con el mapa de Ajustes del mapa y, encima,
/// - la red de senderos de la zona (senderos, pistas y caminos; privados en rojo; rutas señalizadas resaltadas);
/// - la ruta, coloreada por pendiente, superficie o tipo de camino (sin camino: discontinua);
/// - los puntos de paso numerados, que se arrastran;
/// - las banderas de las cimas, los aparcamientos («P») y los sitios útiles junto a la ruta.
/// - antes de editar, el destino y las rutas sugeridas: la elegida opaca, las demás transparentes,
///   cada una con su tiempo; se eligen tocando la línea o la etiqueta.
/// Tocar el mapa añade un punto; tocar la ruta mete uno en medio.
struct DesignerMapView: UIViewRepresentable {
    var center: CLLocationCoordinate2D
    var overlay: TrailOverlay?
    var overlayVersion: Int
    var showTrails: Bool
    var peaks: [Peak]
    var waypoints: [RouteDesign.Waypoint]
    var route: DesignedRoute?
    var track: [TrackPoint]
    var trackSegments: [SegmentInfo]
    var colorMode: RouteDesignerModel.ColorMode
    var resultVersion: Int
    var scrubPoint: GeoPoint?
    var fitToken: Int
    /// Adónde se va (antes de editar no está entre los puntos).
    var destination: RouteDesign.Waypoint?
    /// La ida de cada ruta sugerida, dónde va su etiqueta y su tiempo.
    var approachLines: [[GeoPoint]]
    var approachLabels: [GeoPoint]
    var approachTimes: [String]
    var selectedApproach: Int
    var approachVersion: Int
    /// Los puntos se pueden arrastrar (solo editando).
    var editable: Bool
    var ending: RouteDesign.Ending
    /// Lo que tapa la hoja por abajo, para encuadrar.
    var fitBottom: CGFloat
    var onTapMap: (CLLocationCoordinate2D) -> Void
    var onTapRoute: (CLLocationCoordinate2D) -> Void
    var onTapPeak: (Peak) -> Void
    var onTapPlace: (TrailPlace) -> Void
    var onMoveWaypoint: (UUID, CLLocationCoordinate2D) -> Void
    var onTapApproach: (Int) -> Void
    /// El centro y el zoom del mapa al pararse.
    var onIdle: (CLLocationCoordinate2D, Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MapView {
        let mapView = ReplayScene.makeMapView(frame: .zero)
        // Dos dedos: orbitar alrededor del punto que tocas
        PivotOrbitGesture.install(on: mapView)
        ReplayScene.setInteractive(true, on: mapView)
        mapView.mapboxMap.setCamera(to: CameraOptions(center: center, zoom: 12.8, bearing: 0, pitch: 45))
        context.coordinator.parent = self
        context.coordinator.attach(to: mapView)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        coordinator.update(previous: previous)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: DesignerMapView?
        private weak var mapView: MapView?
        private var cancelables: [AnyCancelable] = []
        private var styleReady = false
        private var drawnOverlay = -1
        private var drawnResult = -1
        private var drawnMarkers = ""
        private var drawnFit = -1
        private var drawnApproaches = -1
        private var drawnPeaks = ""
        private var peakById: [Int64: Peak] = [:]
        /// Fuentes, refugios y miradores junto a la ruta (se rehacen solo al cambiar la ruta).
        private var nearRoute: (version: Int, ids: Set<String>) = (-1, [])
        private var markers: [ViewAnnotation] = []
        private var approachMarkers: [ViewAnnotation] = []
        private var approachOfView: [ObjectIdentifier: Int] = [:]
        private var scrubAnnotation: ViewAnnotation?
        private var peakOfView: [ObjectIdentifier: Peak] = [:]
        private var placeOfView: [ObjectIdentifier: TrailPlace] = [:]
        private var waypointOfView: [ObjectIdentifier: (id: UUID, annotation: ViewAnnotation)] = [:]

        private enum Id {
            static let routeFull = "designer-route-full"
            static let routePieces = "designer-route-pieces"
            static let missing = "designer-missing"
            static let casing = "designer-route-casing"
            static let gradient = "designer-route-gradient"
            static let pieces = "designer-route-pieces-line"
            static let missingLine = "designer-missing-line"
            static let approachesAlt = "designer-approaches-alt"
            static let approachesSel = "designer-approaches-sel"
            static let approachAltCasing = "designer-approaches-alt-casing"
            static let approachAlt = "designer-approaches-alt-line"
            static let approachSelCasing = "designer-approaches-sel-casing"
            static let approachSel = "designer-approaches-sel-line"
            static let peaks = "designer-peaks"
            static let peaksZone = "designer-peaks-zone"
            static let peaksChosen = "designer-peaks-chosen"
            static let flagWhite = "designer-flag-white"
            static let flagAccent = "designer-flag-accent"
            static func trail(_ layer: TrailOverlay.Layer) -> String { "designer-trails-\(layer.rawValue)" }
        }

        func attach(to mapView: MapView) {
            self.mapView = mapView
            let look = MapLook.current
            mapView.mapboxMap.loadStyle(look.styleURI) { [weak self, weak mapView] _ in
                MainActor.assumeIsolated {
                    guard let self, let mapView, let map = mapView.mapboxMap else { return }
                    MapDecor.prepare(map, look: look, detail: true)
                    self.styleReady = true
                    self.drawnOverlay = -1
                    self.drawnResult = -1
                    self.drawnApproaches = -1
                    self.drawnPeaks = ""
                    self.update(previous: nil)
                }
            }
            cancelables.append(mapView.gestures.onMapTap.observe { [weak self] context in
                MainActor.assumeIsolated { self?.tapped(at: context.point, coordinate: context.coordinate) }
            })
            cancelables.append(mapView.mapboxMap.onMapIdle.observe { [weak self, weak mapView] _ in
                MainActor.assumeIsolated {
                    guard let self, let mapView else { return }
                    let camera = mapView.mapboxMap.cameraState
                    self.parent?.onIdle(camera.center, Double(camera.zoom))
                }
            })
        }

        func update(previous: DesignerMapView?) {
            guard let parent, let mapView else { return }
            if styleReady {
                if drawnOverlay != parent.overlayVersion { drawOverlay() }
                setTrailsVisible(parent.showTrails)
                if drawnResult != parent.resultVersion { drawRoute() }
                if drawnApproaches != parent.approachVersion { drawApproaches(on: mapView) }
                drawPeaks()
            }
            if nearRoute.version != parent.resultVersion {
                let ids = parent.route == nil ? [] : (parent.overlay?.places ?? []).filter { place in
                    !place.kind.isStart && parent.track.contains { Geo.distance($0.latitude, $0.longitude, place.point.lat, place.point.lon) < 300 }
                }.map(\.id)
                nearRoute = (parent.resultVersion, Set(ids))
            }
            // Sin la ruta en la clave: al recalcularla no se rehacen las vistas (solo si cambian los sitios junto a ella)
            let markersKey = "\(parent.waypoints.map { "\($0.id)\($0.lat),\($0.lon)\($0.kind)" })|\(parent.peaks.map(\.id))|\(parent.overlayVersion)|\(nearRoute.ids.sorted())|\(parent.destination?.id.uuidString ?? "")|\(parent.editable)|\(parent.ending)"
            if markersKey != drawnMarkers {
                drawnMarkers = markersKey
                drawMarkers(on: mapView)
            }
            drawScrub(on: mapView)
            if drawnFit != parent.fitToken {
                drawnFit = parent.fitToken
                fit()
            }
        }

        // MARK: Toques

        private func tapped(at point: CGPoint, coordinate: CLLocationCoordinate2D) {
            guard let mapView else { return }
            // Un sitio o un punto atienden su propio toque
            if let hit = mapView.hitTest(point, with: nil), isMarker(hit) { return }
            // Una bandera (capa de Mapbox): la más cercana en un cuadro de 44 pt
            let box = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
            let options = RenderedQueryOptions(layerIds: [Id.peaksChosen, Id.peaksZone], filter: nil)
            mapView.mapboxMap.queryRenderedFeatures(with: box, options: options) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if case let .success(features) = result,
                       let value = features.first?.queriedFeature.feature.properties?["peakId"] ?? nil,
                       case let .number(id) = value, let peak = self.peakById[Int64(id)] {
                        UISelectionFeedbackGenerator().selectionChanged()
                        self.parent?.onTapPeak(peak)
                        return
                    }
                    self.tappedMap(at: point, coordinate: coordinate)
                }
            }
        }

        private func tappedMap(at point: CGPoint, coordinate: CLLocationCoordinate2D) {
            guard let parent, let mapView else { return }
            // Una ruta sugerida (la más cercana a menos de 22 pt): elegirla
            if !parent.approachLines.isEmpty {
                var best: (index: Int, distance: CGFloat)?
                for (i, line) in parent.approachLines.enumerated() {
                    let screen = line.map { mapView.mapboxMap.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
                    for (a, b) in zip(screen, screen.dropFirst()) {
                        let d = Self.distance(point, a, b)
                        if d < 22, d < (best?.distance ?? .infinity) { best = (i, d) }
                    }
                }
                if let best {
                    UISelectionFeedbackGenerator().selectionChanged()
                    parent.onTapApproach(best.index)
                    return
                }
            }
            // Cerca de la ruta (a menos de 22 pt en pantalla): un punto en medio
            if let route = parent.route, route.points.count >= 2 {
                let screen = route.points.map { mapView.mapboxMap.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
                for (a, b) in zip(screen, screen.dropFirst()) where Self.distance(point, a, b) < 22 {
                    UISelectionFeedbackGenerator().selectionChanged()
                    parent.onTapRoute(coordinate)
                    return
                }
            }
            UISelectionFeedbackGenerator().selectionChanged()
            parent.onTapMap(coordinate)
        }

        private func isMarker(_ view: UIView) -> Bool {
            var current: UIView? = view
            while let candidate = current, candidate !== mapView {
                let id = ObjectIdentifier(candidate)
                if peakOfView[id] != nil || placeOfView[id] != nil || waypointOfView[id] != nil || approachOfView[id] != nil { return true }
                current = candidate.superview
            }
            return false
        }

        private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let length2 = dx * dx + dy * dy
            let t = length2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length2)) : 0
            let x = a.x + t * dx - p.x, y = a.y + t * dy - p.y
            return (x * x + y * y).squareRoot()
        }

        // MARK: Red de senderos

        private func drawOverlay() {
            guard let parent, let map = mapView?.mapboxMap, let overlay = parent.overlay else { return }
            drawnOverlay = parent.overlayVersion
            for layer in TrailOverlay.Layer.allCases {
                let id = Id.trail(layer)
                if map.layerExists(withId: id) { try? map.removeLayer(withId: id) }
                if map.sourceExists(withId: id) { try? map.removeSource(withId: id) }
                let lines = (overlay.lines[layer] ?? []).map { $0.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }
                guard !lines.isEmpty else { continue }
                var source = GeoJSONSource(id: id)
                source.data = .geometry(.multiLineString(MultiLineString(lines)))
                try? map.addSource(source)
                var line = LineLayer(id: id, source: id)
                line.lineCap = .constant(.round)
                line.lineJoin = .constant(.round)
                line.lineEmissiveStrength = .constant(1)
                switch layer {
                case .marked:
                    line.lineColor = .constant(StyleColor((UIColor(named: "AccentColor") ?? .systemOrange).withAlphaComponent(0.35)))
                    line.lineWidth = .constant(7)
                case .path:
                    line.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.85)))
                    line.lineWidth = .constant(1.6)
                    line.lineDasharray = .constant([2, 1.5])
                case .track:
                    line.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.9)))
                    line.lineWidth = .constant(2.4)
                case .lane:
                    line.lineColor = .constant(StyleColor(UIColor(white: 0.82, alpha: 0.9)))
                    line.lineWidth = .constant(2.4)
                case .restricted:
                    line.lineColor = .constant(StyleColor(DesignerPalette.restricted))
                    line.lineWidth = .constant(2.6)
                    line.lineDasharray = .constant([1, 1])
                }
                try? map.addLayer(line)
            }
            // La ruta y las sugeridas, siempre por encima (y las cimas sobre todo)
            drawnResult = -1
            drawRoute()
            drawnApproaches = -1
            raisePeaks()
        }

        private func setTrailsVisible(_ visible: Bool) {
            guard let map = mapView?.mapboxMap else { return }
            for layer in TrailOverlay.Layer.allCases where map.layerExists(withId: Id.trail(layer)) {
                try? map.setLayerProperty(for: Id.trail(layer), property: "visibility", value: visible ? "visible" : "none")
            }
        }

        // MARK: Ruta

        private func drawRoute() {
            guard let parent, let map = mapView?.mapboxMap else { return }
            drawnResult = parent.resultVersion
            defer { raisePeaks() }
            for id in [Id.gradient, Id.pieces, Id.casing, Id.missingLine] where map.layerExists(withId: id) { try? map.removeLayer(withId: id) }
            for id in [Id.routeFull, Id.routePieces, Id.missing] where map.sourceExists(withId: id) { try? map.removeSource(withId: id) }
            let track = parent.track
            guard track.count >= 2 else { return }
            let coordinates = track.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let accent = UIColor(named: "AccentColor") ?? .systemOrange

            var full = GeoJSONSource(id: Id.routeFull)
            full.data = .geometry(.lineString(LineString(coordinates)))
            full.lineMetrics = true
            try? map.addSource(full)
            var casing = LineLayer(id: Id.casing, source: Id.routeFull)
            casing.lineColor = .constant(StyleColor(UIColor.white.withAlphaComponent(0.95)))
            casing.lineWidth = .constant(9)
            casing.lineCap = .constant(.round)
            casing.lineJoin = .constant(.round)
            casing.lineEmissiveStrength = .constant(1)
            try? map.addLayer(casing)

            if parent.colorMode == .slope {
                var line = LineLayer(id: Id.gradient, source: Id.routeFull)
                if let gradient = MapDecor.slopeGradient(SlopeGradient.stops(track: track)) {
                    line.lineGradient = .expression(gradient)
                } else {
                    line.lineColor = .constant(StyleColor(accent))
                }
                line.lineWidth = .constant(5)
                line.lineCap = .constant(.round)
                line.lineJoin = .constant(.round)
                line.lineEmissiveStrength = .constant(1)
                try? map.addLayer(line)
            } else {
                // Trozos seguidos del mismo color
                var features: [Feature] = []
                var piece: [CLLocationCoordinate2D] = [coordinates[0]]
                var pieceColor: UIColor?
                for (i, info) in parent.trackSegments.enumerated() where i + 1 < coordinates.count {
                    let color = parent.colorMode == .surface ? (info.kind == .offTrail ? info.kind.uiColor : info.surface.uiColor) : info.kind.uiColor
                    if let current = pieceColor, current != color {
                        features.append(Self.feature(piece, current))
                        piece = [coordinates[i]]
                    }
                    pieceColor = color
                    piece.append(coordinates[i + 1])
                }
                if let pieceColor { features.append(Self.feature(piece, pieceColor)) }
                var pieces = GeoJSONSource(id: Id.routePieces)
                pieces.data = .featureCollection(FeatureCollection(features: features))
                try? map.addSource(pieces)
                var line = LineLayer(id: Id.pieces, source: Id.routePieces)
                line.lineColor = .expression(Exp(.toColor) { Exp(.get) { "color" } })
                line.lineWidth = .constant(5)
                line.lineCap = .constant(.round)
                line.lineJoin = .constant(.round)
                line.lineEmissiveStrength = .constant(1)
                try? map.addLayer(line)
            }

            // Etapas sin camino: discontinuas en el color de acento
            var missing: [[CLLocationCoordinate2D]] = []
            for (i, info) in parent.trackSegments.enumerated() where info.missing && i + 1 < coordinates.count {
                missing.append([coordinates[i], coordinates[i + 1]])
            }
            if !missing.isEmpty {
                var source = GeoJSONSource(id: Id.missing)
                source.data = .geometry(.multiLineString(MultiLineString(missing)))
                try? map.addSource(source)
                var line = LineLayer(id: Id.missingLine, source: Id.missing)
                line.lineColor = .constant(StyleColor(accent))
                line.lineWidth = .constant(4)
                line.lineDasharray = .constant([1.2, 1.2])
                line.lineEmissiveStrength = .constant(1)
                try? map.addLayer(line)
            }
        }

        // MARK: Rutas sugeridas

        private func drawApproaches(on mapView: MapView) {
            guard let parent, let map = mapView.mapboxMap else { return }
            drawnApproaches = parent.approachVersion
            defer { raisePeaks() }
            for id in [Id.approachAltCasing, Id.approachAlt, Id.approachSelCasing, Id.approachSel] where map.layerExists(withId: id) {
                try? map.removeLayer(withId: id)
            }
            for id in [Id.approachesAlt, Id.approachesSel] where map.sourceExists(withId: id) { try? map.removeSource(withId: id) }
            for marker in approachMarkers { marker.remove() }
            approachMarkers = []
            approachOfView = [:]
            let lines = parent.approachLines
            guard !lines.isEmpty else { return }
            let accent = UIColor(named: "AccentColor") ?? .systemOrange
            func coordinates(_ line: [GeoPoint]) -> [CLLocationCoordinate2D] {
                line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            }
            func addLine(_ id: String, source: String, color: UIColor, width: Double) {
                var line = LineLayer(id: id, source: source)
                line.lineColor = .constant(StyleColor(color))
                line.lineWidth = .constant(width)
                line.lineCap = .constant(.round)
                line.lineJoin = .constant(.round)
                line.lineEmissiveStrength = .constant(1)
                try? map.addLayer(line)
            }
            // Las otras, transparentes; la elegida, encima y opaca
            let others = lines.indices.filter { $0 != parent.selectedApproach }.map { coordinates(lines[$0]) }
            if !others.isEmpty {
                var source = GeoJSONSource(id: Id.approachesAlt)
                source.data = .geometry(.multiLineString(MultiLineString(others)))
                try? map.addSource(source)
                addLine(Id.approachAltCasing, source: Id.approachesAlt, color: UIColor.white.withAlphaComponent(0.6), width: 8)
                addLine(Id.approachAlt, source: Id.approachesAlt, color: accent.withAlphaComponent(0.42), width: 4.6)
            }
            if lines.indices.contains(parent.selectedApproach) {
                var source = GeoJSONSource(id: Id.approachesSel)
                source.data = .geometry(.lineString(LineString(coordinates(lines[parent.selectedApproach]))))
                try? map.addSource(source)
                addLine(Id.approachSelCasing, source: Id.approachesSel, color: UIColor.white.withAlphaComponent(0.95), width: 9)
                addLine(Id.approachSel, source: Id.approachesSel, color: accent, width: 5.2)
            }
            // El tiempo de cada una; la elegida, por encima
            let selected = parent.selectedApproach
            let order = parent.approachLabels.indices.filter { $0 != selected } + (parent.approachLabels.indices.contains(selected) ? [selected] : [])
            for i in order where i < parent.approachTimes.count {
                let point = parent.approachLabels[i]
                let view = ApproachBubble(text: parent.approachTimes[i], selected: i == parent.selectedApproach)
                view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(approachTapped(_:))))
                approachOfView[ObjectIdentifier(view)] = i
                let annotation = ViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon), view: view)
                annotation.variableAnchors = [ViewAnnotationAnchorConfig(anchor: .bottom)]
                annotation.allowOverlap = true
                mapView.viewAnnotations.add(annotation)
                approachMarkers.append(annotation)
            }
        }

        @objc private func approachTapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, let index = approachOfView[ObjectIdentifier(view)] else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            parent?.onTapApproach(index)
        }

        private static func feature(_ coordinates: [CLLocationCoordinate2D], _ color: UIColor) -> Feature {
            var feature = Feature(geometry: .lineString(LineString(coordinates)))
            feature.properties = ["color": .string(color.hexString)]
            return feature
        }

        // MARK: Marcadores

        private func drawMarkers(on mapView: MapView) {
            guard let parent else { return }
            for marker in markers { marker.remove() }
            markers = []
            peakOfView = [:]
            placeOfView = [:]
            waypointOfView = [:]
            let accent = UIColor(named: "AccentColor") ?? .systemOrange
            var chosen = Set(parent.waypoints.compactMap(\.peakId))
            if let id = parent.destination?.peakId { chosen.insert(id) }

            // Las cimas de la zona van en una capa de Mapbox (`drawPeaks`)
            // El destino, si no lo dibuja ya otra cosa (una cima de la zona o un punto de la ruta)
            if let destination = parent.destination, !parent.waypoints.contains(where: { $0.id == destination.id }),
               destination.peakId == nil || !parent.peaks.contains(where: { $0.id == destination.peakId }) {
                let flag = SummitFlagView(name: destination.name ?? "Destino", elevation: destination.ele, scale: 1.15,
                                          color: accent, planted: true)
                add(flag.annotation(at: CLLocationCoordinate2D(latitude: destination.lat, longitude: destination.lon)), to: mapView)
            }

            // Aparcamientos y salidas siempre; fuentes, refugios y miradores, solo junto a la ruta
            for place in parent.overlay?.places ?? [] where place.kind.isStart || nearRoute.ids.contains(place.id) {
                let view = PlaceMarker(kind: place.kind)
                view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(placeTapped(_:))))
                placeOfView[ObjectIdentifier(view)] = place
                let annotation = ViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: place.point.lat, longitude: place.point.lon), view: view)
                annotation.allowOverlap = false
                add(annotation, to: mapView)
            }

            // Puntos de paso, encima de todo y arrastrables
            for (index, waypoint) in parent.waypoints.enumerated() {
                // Solo ida: el último punto (si no es una cima) es la meta
                let isEnd = parent.ending == .none && index >= 2 && index == parent.waypoints.count - 1 && waypoint.kind != .summit
                let view = WaypointMarker(index: index, kind: waypoint.kind, isEnd: isEnd)
                let annotation = ViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: waypoint.lat, longitude: waypoint.lon), view: view)
                annotation.allowOverlap = true
                if parent.editable {
                    let pan = UIPanGestureRecognizer(target: self, action: #selector(waypointDragged(_:)))
                    view.addGestureRecognizer(pan)
                }
                waypointOfView[ObjectIdentifier(view)] = (waypoint.id, annotation)
                add(annotation, to: mapView)
            }
        }

        private func add(_ annotation: ViewAnnotation, to mapView: MapView) {
            mapView.viewAnnotations.add(annotation)
            markers.append(annotation)
        }

        // MARK: Cimas

        /// Las cimas en dos capas de símbolos: las de la zona, por altitud y sin solaparse (al alejarse
        /// quedan las principales); las elegidas (destino y cimas de la ruta), siempre y en acento.
        private func drawPeaks() {
            guard let parent, let map = mapView?.mapboxMap else { return }
            var chosen = Set(parent.waypoints.compactMap(\.peakId))
            if let id = parent.destination?.peakId { chosen.insert(id) }
            let key = "\(parent.peaks.map(\.id))|\(chosen.sorted())"
            guard key != drawnPeaks else { return }
            drawnPeaks = key
            peakById = Dictionary(parent.peaks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let features: [Feature] = parent.peaks.map { peak in
                var feature = Feature(geometry: .point(Point(CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon))))
                let name = peak.nameEs ?? peak.name
                feature.properties = [
                    "peakId": .number(Double(peak.id)),
                    "label": .string(peak.ele.map { "\(name)\n\($0.groupedInteger) m" } ?? name),
                    "rank": .number(-(peak.ele ?? 0)),
                    "chosen": .number(chosen.contains(peak.id) ? 1 : 0),
                ]
                return feature
            }
            let data = GeoJSONSourceData.featureCollection(FeatureCollection(features: features))
            if map.sourceExists(withId: Id.peaks) {
                map.updateGeoJSONSource(withId: Id.peaks, data: data)
                raisePeaks()
                return
            }
            let accent = UIColor(named: "AccentColor") ?? .systemOrange
            try? map.addImage(SummitFlag.image(.single, scale: 0.85, color: .white), id: Id.flagWhite)
            try? map.addImage(SummitFlag.image(.single, scale: 1.1, color: accent), id: Id.flagAccent)
            var source = GeoJSONSource(id: Id.peaks)
            source.data = data
            try? map.addSource(source)
            func layer(_ id: String, chosen: Bool) -> SymbolLayer {
                var layer = SymbolLayer(id: id, source: Id.peaks)
                layer.filter = Exp(.eq) { Exp(.get) { "chosen" }; chosen ? 1.0 : 0.0 }
                layer.iconImage = .constant(.name(chosen ? Id.flagAccent : Id.flagWhite))
                layer.iconAnchor = .constant(.bottom)
                layer.iconPitchAlignment = .constant(.viewport)
                layer.iconAllowOverlap = .constant(chosen)
                layer.textAllowOverlap = .constant(chosen)
                layer.symbolSortKey = .expression(Exp(.get) { "rank" })
                layer.textField = .expression(Exp(.get) { "label" })
                layer.textFont = .constant(["DIN Pro Medium", "Arial Unicode MS Regular"])
                layer.textSize = .constant(chosen ? 14 : 12)
                layer.textColor = .constant(StyleColor(.white))
                layer.textHaloColor = .constant(StyleColor(UIColor.black.withAlphaComponent(0.6)))
                layer.textHaloWidth = .constant(1.3)
                layer.textAnchor = .constant(.left)
                layer.textJustify = .constant(.left)
                layer.textOffset = .constant([1.4, -1.6])
                // Sin sitio para el nombre, la bandera sola
                layer.textOptional = .constant(true)
                layer.iconEmissiveStrength = .constant(1)
                layer.textEmissiveStrength = .constant(1)
                return layer
            }
            try? map.addLayer(layer(Id.peaksZone, chosen: false))
            try? map.addLayer(layer(Id.peaksChosen, chosen: true))
        }

        /// Las cimas, por encima de los senderos, la ruta y las sugeridas.
        private func raisePeaks() {
            guard let map = mapView?.mapboxMap else { return }
            for id in [Id.peaksZone, Id.peaksChosen] where map.layerExists(withId: id) {
                try? map.moveLayer(withId: id, to: .default)
            }
        }

        @objc private func peakTapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, let peak = peakOfView[ObjectIdentifier(view)] else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            parent?.onTapPeak(peak)
        }

        @objc private func placeTapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, let place = placeOfView[ObjectIdentifier(view)] else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            parent?.onTapPlace(place)
        }

        @objc private func waypointDragged(_ recognizer: UIPanGestureRecognizer) {
            guard let mapView, let view = recognizer.view, let entry = waypointOfView[ObjectIdentifier(view)] else { return }
            let coordinate = mapView.mapboxMap.coordinate(for: recognizer.location(in: mapView))
            switch recognizer.state {
            case .began:
                // Mientras se arrastra el punto, el mapa no se mueve
                mapView.gestures.options.panEnabled = false
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                view.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)
            case .changed:
                entry.annotation.annotatedFeature = .geometry(Point(coordinate))
            case .ended:
                mapView.gestures.options.panEnabled = true
                view.transform = .identity
                parent?.onMoveWaypoint(entry.id, coordinate)
            default:
                mapView.gestures.options.panEnabled = true
                view.transform = .identity
            }
        }

        private func drawScrub(on mapView: MapView) {
            guard let point = parent?.scrubPoint else {
                scrubAnnotation?.remove()
                scrubAnnotation = nil
                return
            }
            let coordinate = CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
            if let scrubAnnotation {
                scrubAnnotation.annotatedFeature = .geometry(Point(coordinate))
            } else {
                let dot = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
                dot.backgroundColor = UIColor(named: "AccentColor") ?? .systemOrange
                dot.layer.cornerRadius = 8
                dot.layer.borderColor = UIColor.white.cgColor
                dot.layer.borderWidth = 3
                let annotation = ViewAnnotation(coordinate: coordinate, view: dot)
                annotation.allowOverlap = true
                mapView.viewAnnotations.add(annotation)
                scrubAnnotation = annotation
            }
        }

        // MARK: Cámara

        private func fit() {
            guard let parent, let mapView else { return }
            var coordinates: [CLLocationCoordinate2D]
            if parent.track.count >= 2 {
                coordinates = parent.track.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            } else if !parent.approachLines.isEmpty {
                coordinates = parent.approachLines.flatMap { $0 }.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            } else {
                coordinates = parent.waypoints.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                if coordinates.isEmpty, let destination = parent.destination {
                    coordinates = [CLLocationCoordinate2D(latitude: destination.lat, longitude: destination.lon)]
                }
            }
            if coordinates.count >= 2, let camera = try? mapView.mapboxMap.camera(
                for: coordinates, camera: CameraOptions(bearing: 0, pitch: 45),
                coordinatesPadding: UIEdgeInsets(top: 110, left: 40, bottom: parent.fitBottom, right: 40), maxZoom: 15, offset: nil
            ) {
                mapView.camera.ease(to: camera, duration: 1.0)
            } else if let only = coordinates.first {
                mapView.camera.ease(to: CameraOptions(center: only, zoom: 13.4, pitch: 45), duration: 1.0)
            }
        }
    }
}

/// Un punto de paso: la salida con un monigote, el resto numerados (las cimas en el color de acento).
private final class WaypointMarker: UIView {
    init(index: Int, kind: RouteDesign.Waypoint.Kind, isEnd: Bool = false) {
        super.init(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
        let accent = UIColor(named: "AccentColor") ?? .systemOrange
        let isStart = index == 0 && (kind == .start || kind == .parking)
        backgroundColor = isStart || isEnd ? UIColor(white: 0.1, alpha: 1) : kind == .summit ? accent : .white
        layer.cornerRadius = 8
        layer.borderColor = UIColor.white.cgColor
        layer.borderWidth = 2.5
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        if isStart || isEnd {
            let icon = UIImageView(image: UIImage(systemName: isEnd ? "flag.checkered" : kind == .parking ? "p.square" : "figure.hiking"))
            icon.tintColor = .white
            icon.frame = bounds.insetBy(dx: 7, dy: 7)
            icon.contentMode = .scaleAspectFit
            addSubview(icon)
        } else {
            let label = UILabel(frame: bounds)
            label.text = "\(index)"
            label.textAlignment = .center
            label.font = UIFont.sarrio(13, .bold)
            label.textColor = kind == .summit ? .white : accent
            addSubview(label)
        }
        isUserInteractionEnabled = true
        accessibilityLabel = isStart ? "Salida" : isEnd ? "Final" : "Punto \(index)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// La etiqueta de una ruta sugerida: su tiempo en un globo con pico hacia la línea. La elegida, en el
/// color de acento.
private final class ApproachBubble: UIView {
    init(text: String, selected: Bool) {
        let accent = UIColor(named: "AccentColor") ?? .systemOrange
        let label = UILabel()
        label.text = text
        label.font = UIFont.sarrio(13.5, .semibold)
        label.textColor = selected ? .white : UIColor(white: 0.08, alpha: 1)
        label.sizeToFit()
        let width = ceil(label.bounds.width) + 18, body: CGFloat = 26, tip: CGFloat = 6
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: body + tip))
        let shape = CAShapeLayer()
        let path = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: body), cornerRadius: 6)
        path.move(to: CGPoint(x: width / 2 - 6, y: body - 0.5))
        path.addLine(to: CGPoint(x: width / 2, y: body + tip))
        path.addLine(to: CGPoint(x: width / 2 + 6, y: body - 0.5))
        path.close()
        shape.path = path.cgPath
        shape.fillColor = (selected ? accent : .white).cgColor
        layer.addSublayer(shape)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 2)
        label.frame = CGRect(x: 0, y: 0, width: width, height: body)
        label.textAlignment = .center
        addSubview(label)
        isUserInteractionEnabled = true
        accessibilityLabel = "Ruta de \(text)"
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Un sitio útil: aparcamiento, inicio de sendero, fuente, refugio o mirador.
private final class PlaceMarker: UIView {
    init(kind: TrailPlace.Kind) {
        super.init(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        let symbol: String
        let tint: UIColor
        switch kind {
        case .parking: symbol = "p.square.fill"; tint = UIColor(red: 0.16, green: 0.40, blue: 0.80, alpha: 1)
        case .trailhead: symbol = "signpost.right.fill"; tint = UIColor(red: 0.30, green: 0.30, blue: 0.34, alpha: 1)
        case .water: symbol = "drop.fill"; tint = UIColor(red: 0.20, green: 0.55, blue: 0.85, alpha: 1)
        case .hut, .wildernessHut, .shelter: symbol = "house.fill"; tint = UIColor(red: 0.55, green: 0.35, blue: 0.22, alpha: 1)
        case .viewpoint: symbol = "binoculars.fill"; tint = UIColor(red: 0.35, green: 0.35, blue: 0.40, alpha: 1)
        }
        backgroundColor = .white
        layer.cornerRadius = 6
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = tint
        icon.frame = bounds.insetBy(dx: 4, dy: 4)
        icon.contentMode = .scaleAspectFit
        addSubview(icon)
        isUserInteractionEnabled = true
        accessibilityLabel = kind.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private extension UIColor {
    /// «#4f8f5a» (para las propiedades de GeoJSON).
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
