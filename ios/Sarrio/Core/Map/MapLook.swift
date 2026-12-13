import CoreLocation
@_spi(Experimental) import MapboxMaps
import SarrioKit
import SwiftUI
import UIKit

/// Ajustes → Ajustes del mapa: el mapa base de los mapas 3D de montaña (el vuelo, el vídeo y los
/// mapas de las cumbres) y si llevan curvas de nivel y senderos. Por defecto, el satélite de siempre
/// sin curvas. Se guarda en el iPhone al elegirlo. El globo y las rutas del feed van siempre en satélite.
enum MapLook: String, CaseIterable, Identifiable {
    /// Foto aérea con relieve 3D (el de siempre)
    case satellite
    /// Mapa de montaña: curvas, senderos, refugios y nombres (Mapbox Outdoors)
    case topo
    /// Sin foto: el relieve en tonos suaves (Mapbox Standard, tema «faded»)
    case relief

    static let key = "map.look"
    static let contoursKey = "map.contours"
    /// «Árboles 3D (experimental)»: Standard con árboles y el satélite debajo.
    static let treesKey = "map.trees3D"

    static var current: MapLook { MapLook(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .satellite }
    /// Curvas de nivel y senderos encima (el topográfico ya los trae).
    static var contours: Bool { UserDefaults.standard.bool(forKey: contoursKey) && current.allowsContours }
    static var trees3D: Bool { UserDefaults.standard.bool(forKey: treesKey) && current.allowsTrees }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .satellite: "Satélite"
        case .topo: "Topográfico"
        case .relief: "Relieve"
        }
    }

    var subtitle: String {
        switch self {
        case .satellite: "Foto aérea con el relieve en 3D"
        case .topo: "Curvas de nivel, senderos, refugios y nombres"
        case .relief: "Sin foto: el relieve en tonos suaves"
        }
    }

    var symbol: String {
        switch self {
        case .satellite: "globe.europe.africa"
        case .topo: "map"
        case .relief: "mountain.2"
        }
    }

    /// El estilo de Mapbox (los árboles 3D van sobre Standard con el satélite debajo).
    var styleURI: StyleURI {
        switch self {
        case .satellite: MapLook.trees3D ? .standard : .standardSatellite
        case .topo: .outdoors
        case .relief: .standard
        }
    }

    /// Estilos de la familia Standard (luz del sol, configuración del mapa base, *slots*).
    var isStandard: Bool { self != .topo }
    var allowsContours: Bool { self != .topo }
    var allowsTrees: Bool { self != .topo }
    /// El topográfico ya nombra los picos: no hace falta añadir los del entorno.
    var namesPeaks: Bool { self == .topo }
}

/// Lo que se pone encima del mapa base en los mapas 3D de montaña, según `MapLook`: el relieve, el
/// sombreado, la atmósfera, las curvas y senderos, los picos del entorno y el degradado de la ruta.
@MainActor
enum MapDecor {
    private static let satelliteSource = "sarrio-satellite"
    private static let satelliteLayer = "sarrio-satellite"
    private static let hillshadeSource = "sarrio-hillshade-dem"
    private static let hillshadeLayer = "sarrio-hillshade"
    private static let contourSource = "sarrio-contours"
    private static let contourLayer = "sarrio-contour"
    private static let contourIndexLayer = "sarrio-contour-index"
    private static let contourLabelLayer = "sarrio-contour-label"
    private static let trailSource = "sarrio-trails"
    private static let trailLayer = "sarrio-trail"
    private static let peaksSource = "sarrio-around"
    private static let peaksLayer = "sarrio-around-label"
    private static let detailSource = "sarrio-satellite-detail"
    private static let detailLayer = "sarrio-satellite-detail"

    /// Con el estilo ya cargado: la configuración del mapa elegido, el relieve 3D, el sombreado y la
    /// atmósfera, y las curvas y senderos si están activadas. `lightPreset`: la luz del sol (Standard).
    /// `detail`: el satélite al máximo detalle de cerca (los mapas que se miran y se acercan con los dedos).
    static func prepare(_ map: StyleManager, look: MapLook = .current, lightPreset: String? = nil, detail: Bool = false) {
        var config: [String: Any] = [:]
        switch look {
        case .satellite:
            config = ["showPointOfInterestLabels": false, "showTransitLabels": false, "showRoadLabels": false]
            if MapLook.trees3D {
                config.merge(["show3dObjects": true, "show3dTrees": true, "show3dBuildings": true, "show3dLandmarks": false,
                              "showRoadsAndTransit": false, "showPedestrianRoads": false]) { $1 }
            }
        case .relief:
            let trees = MapLook.trees3D
            config = ["theme": "faded", "showPointOfInterestLabels": false, "showTransitLabels": false, "showRoadLabels": false,
                      "showPedestrianRoads": false, "show3dObjects": trees, "show3dTrees": trees, "show3dBuildings": trees,
                      "show3dLandmarks": false]
        case .topo:
            break
        }
        if look.isStandard, let lightPreset { config["lightPreset"] = lightPreset }
        for (key, value) in config { try? map.setStyleImportConfigProperty(for: "basemap", config: key, value: value) }

        ReplayScene.addTerrain(to: map)
        if look == .satellite && MapLook.trees3D { addSatelliteUnderTrees(map) }
        // El topográfico trae su propio sombreado
        if detail && look == .satellite { addDetailImagery(map) }
        if look != .topo { addHillshade(map, strong: look == .relief) }
        // Profundidad aérea: las cumbres lejanas se aclaran hacia el horizonte, sin tapar las cercanas
        try? map.setAtmosphereProperty("range", value: [1.5, 14])
        try? map.setAtmosphereProperty("horizon-blend", value: 0.08)
        if MapLook.contours && look.allowsContours { addContoursAndTrails(map, onPhoto: look == .satellite) }
    }

    /// Con árboles 3D: los árboles y edificios de Standard, sin carreteras, y el satélite debajo.
    private static func addSatelliteUnderTrees(_ map: StyleManager) {
        if !map.sourceExists(withId: satelliteSource) {
            var satellite = RasterSource(id: satelliteSource)
            satellite.url = "mapbox://mapbox.satellite"
            satellite.tileSize = 512
            try? map.addSource(satellite)
        }
        if !map.layerExists(withId: satelliteLayer) {
            // Encima del suelo de Standard y debajo de los árboles y edificios 3D
            var layer = RasterLayer(id: satelliteLayer, source: satelliteSource)
            layer.slot = .bottom
            try? map.addLayer(layer)
        }
    }

    /// De cerca, el satélite con el doble de detalle: las mismas imágenes de Mapbox pedidas en teselas de
    /// 256 (un nivel de zoom más que las del estilo). Solo desde el zoom 12: de lejos no se nota y
    /// cargaría el cuádruple de teselas. Debajo del sombreado, de la ruta y de las banderas.
    static func addDetailImagery(_ map: StyleManager) {
        if !map.sourceExists(withId: detailSource) {
            var source = RasterSource(id: detailSource)
            source.url = "mapbox://mapbox.satellite"
            source.tileSize = 256
            try? map.addSource(source)
        }
        guard !map.layerExists(withId: detailLayer) else { return }
        var layer = RasterLayer(id: detailLayer, source: detailSource)
        layer.slot = .bottom
        layer.minZoom = 12
        try? map.addLayer(layer)
    }

    /// Sombreado del relieve: sutil sobre el satélite (marca crestas y canales); más marcado en el
    /// relieve sin foto, que es lo que da forma a las montañas.
    private static func addHillshade(_ map: StyleManager, strong: Bool) {
        if !map.sourceExists(withId: hillshadeSource) {
            var dem = RasterDemSource(id: hillshadeSource)
            dem.url = "mapbox://mapbox.mapbox-terrain-dem-v1"
            dem.tileSize = 512
            try? map.addSource(dem)
        }
        guard !map.layerExists(withId: hillshadeLayer) else { return }
        var shade = HillshadeLayer(id: hillshadeLayer, source: hillshadeSource)
        shade.slot = .bottom
        shade.hillshadeShadowColor = .constant(StyleColor(UIColor(red: 0.05, green: 0.08, blue: 0.16, alpha: strong ? 0.42 : 0.26)))
        shade.hillshadeHighlightColor = .constant(StyleColor(UIColor(white: 1, alpha: strong ? 0.18 : 0.06)))
        shade.hillshadeAccentColor = .constant(StyleColor(UIColor(red: 0.05, green: 0.08, blue: 0.16, alpha: strong ? 0.24 : 0.18)))
        shade.hillshadeExaggeration = .constant(strong ? 0.75 : 0.45)
        shade.hillshadeIlluminationAnchor = .constant(.map)
        try? map.addLayer(shade)
    }

    // MARK: Curvas de nivel y senderos

    /// Curvas de nivel (Mapbox Terrain: cada 10 m de cerca; las de 100 m, más marcadas y con su cota) y
    /// los caminos de OpenStreetMap (Mapbox Streets: sendas y pistas), finos y discontinuos.
    private static func addContoursAndTrails(_ map: StyleManager, onPhoto: Bool) {
        // Blanco sobre la foto; marrón tierra sobre el relieve claro
        let ink = onPhoto ? UIColor.white : UIColor(red: 0.42, green: 0.30, blue: 0.20, alpha: 1)
        let halo = onPhoto ? UIColor.black.withAlphaComponent(0.45) : UIColor.white.withAlphaComponent(0.8)
        let ele = Exp(operator: .get, arguments: [.string("ele")])
        let everyHundred = Exp(operator: .eq, arguments: [.expression(Exp(operator: .mod, arguments: [.expression(ele), .number(100)])), .number(0)])
        let notHundred = Exp(operator: .neq, arguments: [.expression(Exp(operator: .mod, arguments: [.expression(ele), .number(100)])), .number(0)])

        if !map.sourceExists(withId: contourSource) {
            var source = VectorSource(id: contourSource)
            source.url = "mapbox://mapbox.mapbox-terrain-v2"
            try? map.addSource(source)
        }
        if !map.layerExists(withId: contourLayer) {
            var lines = LineLayer(id: contourLayer, source: contourSource)
            lines.sourceLayer = "contour"
            lines.slot = .bottom
            lines.filter = notHundred
            lines.lineColor = .constant(StyleColor(ink))
            lines.lineOpacity = .constant(onPhoto ? 0.22 : 0.3)
            lines.lineWidth = .constant(0.6)
            lines.lineEmissiveStrength = .constant(0.8)
            try? map.addLayer(lines)
        }
        if !map.layerExists(withId: contourIndexLayer) {
            var index = LineLayer(id: contourIndexLayer, source: contourSource)
            index.sourceLayer = "contour"
            index.slot = .bottom
            index.filter = everyHundred
            index.lineColor = .constant(StyleColor(ink))
            index.lineOpacity = .constant(onPhoto ? 0.45 : 0.55)
            index.lineWidth = .constant(1.1)
            index.lineEmissiveStrength = .constant(0.8)
            try? map.addLayer(index)
        }
        if !map.layerExists(withId: contourLabelLayer) {
            var labels = SymbolLayer(id: contourLabelLayer, source: contourSource)
            labels.sourceLayer = "contour"
            labels.slot = .middle
            labels.filter = everyHundred
            labels.minZoom = 12.5
            labels.symbolPlacement = .constant(.line)
            labels.textField = .expression(metres(ele))
            labels.textFont = .constant(["DIN Pro Medium", "Arial Unicode MS Regular"])
            labels.textSize = .constant(10)
            labels.textMaxAngle = .constant(25)
            labels.textPadding = .constant(24)
            labels.textColor = .constant(StyleColor(ink.withAlphaComponent(0.9)))
            labels.textHaloColor = .constant(StyleColor(halo))
            labels.textHaloWidth = .constant(1)
            labels.textEmissiveStrength = .constant(0.8)
            try? map.addLayer(labels)
        }

        if !map.sourceExists(withId: trailSource) {
            var source = VectorSource(id: trailSource)
            source.url = "mapbox://mapbox.mapbox-streets-v8"
            try? map.addSource(source)
        }
        if !map.layerExists(withId: trailLayer) {
            var trails = LineLayer(id: trailLayer, source: trailSource)
            trails.sourceLayer = "road"
            trails.slot = .middle
            trails.minZoom = 11
            trails.filter = Exp(operator: .match, arguments: [
                .expression(Exp(operator: .get, arguments: [.string("class")])),
                .stringArray(["path", "track"]), .boolean(true), .boolean(false),
            ])
            trails.lineColor = .constant(StyleColor(onPhoto ? UIColor(red: 1, green: 0.95, blue: 0.85, alpha: 1) : UIColor(red: 0.45, green: 0.22, blue: 0.12, alpha: 1)))
            trails.lineOpacity = .constant(onPhoto ? 0.75 : 0.8)
            trails.lineWidth = .constant(1.2)
            trails.lineDasharray = .constant([2, 1.5])
            trails.lineEmissiveStrength = .constant(0.8)
            try? map.addLayer(trails)
        }
    }

    /// «2400 m» (como las altitudes del resto de la app).
    private static func metres(_ ele: Exp) -> Exp {
        Exp(operator: .concat, arguments: [.expression(Exp(operator: .toString, arguments: [.expression(ele)])), .string(" m")])
    }

    // MARK: Picos del entorno

    /// Nombra los picos de alrededor (nombre y altitud, en blanco con halo). Mapbox los reparte sin
    /// solaparlos (primero los más altos) y esconde los que tapa el relieve. El topográfico ya los
    /// nombra. Se puede llamar otra vez para cambiar la lista.
    static func setSurroundingPeaks(_ peaks: [Peak], on map: StyleManager, look: MapLook = .current) {
        guard !look.namesPeaks else { return }
        let features = peaks.compactMap { peak -> Feature? in
            guard let ele = peak.ele else { return nil }
            var feature = Feature(geometry: .point(Point(CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon))))
            feature.properties = [
                "label": .string("\(peak.displayName)\n\(ele.groupedInteger) m"),
                "ele": .number(ele),
            ]
            return feature
        }
        let data = GeoJSONSourceData.featureCollection(FeatureCollection(features: features))
        if map.sourceExists(withId: peaksSource) {
            map.updateGeoJSONSource(withId: peaksSource, data: data)
        } else {
            var source = GeoJSONSource(id: peaksSource)
            source.data = data
            try? map.addSource(source)
        }
        guard !map.layerExists(withId: peaksLayer) else { return }
        var labels = SymbolLayer(id: peaksLayer, source: peaksSource)
        labels.slot = .top
        labels.textField = .expression(Exp(operator: .get, arguments: [.string("label")]))
        labels.textFont = .constant(["DIN Pro Medium", "Arial Unicode MS Regular"])
        labels.textSize = .constant(11.5)
        labels.textLineHeight = .constant(1.15)
        labels.textJustify = .constant(.center)
        labels.textAnchor = .constant(.bottom)
        labels.textPadding = .constant(10)
        labels.textAllowOverlap = .constant(false)
        // Los más altos primero (la clave más baja gana el sitio)
        labels.symbolSortKey = .expression(Exp(operator: .product, arguments: [.number(-1), .expression(Exp(operator: .get, arguments: [.string("ele")]))]))
        labels.textColor = .constant(StyleColor(.white))
        labels.textHaloColor = .constant(StyleColor(UIColor.black.withAlphaComponent(0.55)))
        labels.textHaloWidth = .constant(1.2)
        labels.textHaloBlur = .constant(0.4)
        labels.textEmissiveStrength = .constant(1)
        try? map.addLayer(labels)
    }

    // MARK: Ruta por pendiente

    /// El degradado de la línea de la ruta por pendiente (sobre `line-progress`; la fuente necesita
    /// `lineMetrics`). nil si la ruta no trae altitud: entonces va en el color de acento.
    static func slopeGradient(_ stops: [SlopeStop]) -> Exp? {
        guard stops.count >= 2 else { return nil }
        var arguments: [Exp.Argument] = [.expression(Exp(.linear)), .expression(Exp(.lineProgress))]
        for stop in stops {
            arguments.append(.number(stop.progress))
            arguments += stop.slopeClass.uiColor.expressionArguments
        }
        return Exp(operator: .interpolate, arguments: arguments)
    }
}

// MARK: - Colores de pendiente

extension SlopeClass {
    /// De suave a muy dura: verde, amarillo, naranja, rojo y granate (los del perfil de la ficha).
    private var rgb: (Double, Double, Double) {
        switch self {
        case .flat: (0.55, 0.75, 0.45)
        case .easy: (0.85, 0.78, 0.30)
        case .moderate: (0.95, 0.58, 0.20)
        case .hard: (0.90, 0.33, 0.16)
        case .veryHard: (0.70, 0.12, 0.14)
        }
    }

    var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
    var uiColor: UIColor { UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) }
}

// MARK: - Picos del entorno

extension PeakPackStore {
    /// Los picos que se ven alrededor de una ruta (o de una cima) para nombrarlos en el mapa, sin las
    /// cumbres de la salida. Sin red, los de la copia de la app; si no hay, ninguno.
    func surroundings(of route: [GeoPoint], excluding summits: [GeoPoint] = [], margin: Double = 2_500) async -> [Peak] {
        let points = route.map { TrackPoint(latitude: $0.lat, longitude: $0.lon) }
        guard let box = BoundingBox(points: points)?.expanded(byMeters: margin) else { return [] }
        var candidates: [Peak] = []
        for cell in Geo.geohashCells(covering: box, precision: 4) {
            candidates += (try? await peaks(in: cell)) ?? []
        }
        return SurroundingPeaks.select(from: candidates, near: route, excluding: summits, margin: margin)
    }
}
