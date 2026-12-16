import CoreLocation
import Foundation
import MapboxCommon
@_spi(Experimental) import MapboxMaps

/// Guarda en el iPhone, en segundo plano, lo que los mapas 3D necesitan para abrirse rápido:
///
/// - el estilo Standard Satellite (configuración, fuentes, iconos), para que ningún mapa lo espere;
/// - el globo a baja resolución (zoom 0-4), para la pestaña Globo;
/// - satélite y relieve alrededor de tus cumbres (unos 3 km, zoom 10-14), para el detalle del pico,
///   la cabecera de la biblioteca y el replay.
///
/// Las imágenes de satélite no pueden ir dentro de la app (lo impiden los términos de Mapbox):
/// se descargan con el sistema offline de Mapbox, solo con wifi y como mucho una vez al día.
@MainActor
final class MapPrefetcher {
    static let shared = MapPrefetcher()

    private let offline = OfflineManager()
    private var cancelables: [Cancelable] = []
    private var running = false
    private static let lastRunKey = "map.prefetch.lastRun"
    private static let lastPeaksKey = "map.prefetch.peaks"
    /// Cumbres más recientes con su zona guardada (las tiles cuentan en el uso de Mapbox).
    private static let maxPeaks = 40

    private init() {}

    /// Lo que el usuario ya ha visto se queda en el iPhone: el caché de teselas de Mapbox crece hasta
    /// 2 GB (por defecto es pequeño y se vacía pronto). Se llama al arrancar, antes de crear mapas.
    static func configureCache() {
        TileStore.default.setOptionForKey(TileStoreOptions.diskQuota, value: NSNumber(value: Int64(2) * 1024 * 1024 * 1024))
    }

    func prefetch(peaks: [PeakRef]) {
        guard !running else { return }
        let defaults = UserDefaults.standard
        let ids = peaks.prefix(Self.maxPeaks).map { String($0.id) }.joined(separator: ",")
        let last = defaults.double(forKey: Self.lastRunKey)
        // Una vez al día, salvo que haya cumbres nuevas
        if Date().timeIntervalSince1970 - last < 24 * 3600, defaults.string(forKey: Self.lastPeaksKey) == ids { return }
        running = true
        defaults.set(Date().timeIntervalSince1970, forKey: Self.lastRunKey)
        defaults.set(ids, forKey: Self.lastPeaksKey)

        // El satélite (el globo) y el mapa elegido en Ajustes del mapa, si es otro
        if let packOptions = StylePackLoadOptions(glyphsRasterizationMode: .ideographsRasterizedLocally, metadata: ["sarrio": "style"], acceptExpired: true) {
            for style in Set([StyleURI.standardSatellite.rawValue, MapLook.current.styleURI.rawValue]).compactMap(StyleURI.init(rawValue:)) {
                cancelables.append(offline.loadStylePack(for: style, loadOptions: packOptions) { _ in })
            }
        }

        // El globo entero a poca resolución
        let world = Polygon([[
            CLLocationCoordinate2D(latitude: -80, longitude: -180), CLLocationCoordinate2D(latitude: -80, longitude: 180),
            CLLocationCoordinate2D(latitude: 80, longitude: 180), CLLocationCoordinate2D(latitude: 80, longitude: -180),
            CLLocationCoordinate2D(latitude: -80, longitude: -180),
        ]])
        load(region: "sarrio-world", area: world, zoom: 0...4)

        // Alrededor de cada cumbre: el mapa elegido y el relieve
        for peak in peaks.prefix(Self.maxPeaks) {
            load(region: "sarrio-peak-\(peak.id)", area: Self.square(around: peak.coordinate, meters: 3_000), zoom: 10...14,
                 style: MapLook.current.styleURI, tilesets: Self.lookTilesets)
        }
        running = false
    }

    /// Además del estilo, el relieve 3D y, con curvas de nivel y senderos, Mapbox Terrain y Streets.
    private static var lookTilesets: [String] {
        var tilesets = ["mapbox://mapbox.mapbox-terrain-dem-v1"]
        if MapLook.contours { tilesets += ["mapbox://mapbox.mapbox-terrain-v2", "mapbox://mapbox.mapbox-streets-v8"] }
        return tilesets
    }

    private func load(region id: String, area: Polygon, zoom: ClosedRange<UInt8>, style: StyleURI = .standardSatellite,
                      tilesets: [String] = ["mapbox://mapbox.mapbox-terrain-dem-v1"]) {
        let descriptor = offline.createTilesetDescriptor(for: TilesetDescriptorOptions(
            styleURI: style,
            zoomRange: zoom,
            tilesets: tilesets
        ))
        guard let options = TileRegionLoadOptions(
            geometry: .polygon(area),
            descriptors: [descriptor],
            metadata: ["sarrio": id],
            acceptExpired: true,
            networkRestriction: .disallowExpensive
        ) else { return }
        cancelables.append(TileStore.default.loadTileRegion(forId: id, loadOptions: options) { _ in })
    }

    // MARK: El mapa de una ruta (para su vídeo 3D)

    /// Rutas con su mapa guardado, la más reciente primero (las de más se borran).
    private static let routesKey = "map.prefetch.routes"
    private static let maxRoutes = 10

    /// Descarga en paralelo el satélite y el relieve por donde pasa el replay de una salida, para que
    /// el vídeo 3D no tenga que esperarlos vista a vista:
    /// - lejos: la caja de la ruta con 3 km de margen (zoom 10-14), para las vistas amplias;
    /// - cerca: un pasillo a lo largo de la ruta (zoom 15-16), donde la cámara sigue al montañero.
    /// Al compartir la pide el usuario, así que vale con datos móviles (`cellular`); por adelantado (al
    /// mirar la salida un rato), solo con wifi. Si la zona ya estaba guardada, termina enseguida.
    /// Devuelve si quedó completa.
    func prefetchRoute(activityId: String, points: [CLLocationCoordinate2D], cellular: Bool = true,
                       progress: @escaping @MainActor @Sendable (Double) -> Void) async -> Bool {
        guard points.count >= 2 else { return false }
        remember(route: activityId)
        let far = "sarrio-route-\(activityId)-far"
        let near = "sarrio-route-\(activityId)-near"
        guard let farOptions = TileRegionLoadOptions(
            geometry: .polygon(Self.box(around: points, margin: 3_000)),
            descriptors: [routeDescriptor(zoom: 10...14)],
            metadata: ["sarrio": far],
            acceptExpired: true,
            networkRestriction: cellular ? .none : .disallowExpensive
        ), let nearOptions = TileRegionLoadOptions(
            geometry: .multiPolygon(Self.corridor(along: points)),
            descriptors: [routeDescriptor(zoom: 15...16)],
            metadata: ["sarrio": near],
            acceptExpired: true,
            networkRestriction: cellular ? .none : .disallowExpensive
        ) else { return false }
        return await loadRegions([(far, farOptions), (near, nearOptions)], progress: progress)
    }

    /// El mapa elegido en Ajustes del mapa y el relieve, a esos zooms.
    private func routeDescriptor(zoom: ClosedRange<UInt8>) -> TilesetDescriptor {
        offline.createTilesetDescriptor(for: TilesetDescriptorOptions(
            styleURI: MapLook.current.styleURI,
            zoomRange: zoom,
            tilesets: Self.lookTilesets
        ))
    }

    /// Descarga varias zonas a la vez (TileStore reparte las peticiones). True si todas quedaron
    /// completas. Se cancela con la tarea.
    private func loadRegions(_ regions: [(id: String, options: TileRegionLoadOptions)],
                             progress: @escaping @MainActor @Sendable (Double) -> Void) async -> Bool {
        let state = RegionLoads(count: regions.count)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                state.continuation = continuation
                for (id, options) in regions {
                    state.add(TileStore.default.loadTileRegion(forId: id, loadOptions: options, progress: { @Sendable loaded in
                        let fraction = state.progress(id, done: loaded.completedResourceCount, total: loaded.requiredResourceCount)
                        Task { @MainActor in progress(fraction) }
                    }, completion: { @Sendable result in
                        switch result {
                        case .success(let region):
                            state.finish(ok: region.completedResourceCount >= region.requiredResourceCount)
                        case .failure:
                            state.finish(ok: false)
                        }
                    }))
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    // MARK: Rutas por hacer, para usarlas sin conexión

    /// Las zonas de TileStore de una ruta por hacer: lejos (la caja) y cerca (el pasillo).
    static func plannedRegionIds(_ routeId: String) -> [String] {
        ["sarrio-planned-\(routeId)-far", "sarrio-planned-\(routeId)-near"]
    }

    /// Descarga lo que hace falta para seguir una ruta sin cobertura, en los dos mapas de la
    /// navegación (satélite 3D y Outdoors, con senderos y curvas de nivel) y con el relieve:
    /// - los dos estilos (configuración, fuentes, iconos);
    /// - la caja de la ruta con 3 km de margen (zoom 10-14);
    /// - un pasillo a lo largo de la ruta (zoom 15-16).
    /// La pide el usuario, así que vale con datos móviles (la ficha avisa de que mejor con wifi).
    func downloadPlannedRoute(id: String, points: [CLLocationCoordinate2D],
                              progress: @escaping @MainActor @Sendable (Double) -> Void) async -> Bool {
        guard points.count >= 2 else { return false }
        for style in [StyleURI.standardSatellite, .outdoors] { await loadStylePack(style) }
        let ids = Self.plannedRegionIds(id)
        guard let farOptions = TileRegionLoadOptions(
            geometry: .polygon(Self.box(around: points, margin: 3_000)),
            descriptors: Self.navigationStyles.map { plannedDescriptor($0, zoom: 10...14) },
            metadata: ["sarrio": ids[0]],
            acceptExpired: true,
            networkRestriction: .none
        ), let nearOptions = TileRegionLoadOptions(
            geometry: .multiPolygon(Self.corridor(along: points)),
            descriptors: Self.navigationStyles.map { plannedDescriptor($0, zoom: 15...16) },
            metadata: ["sarrio": ids[1]],
            acceptExpired: true,
            networkRestriction: .none
        ) else { return false }
        return await loadRegions([(ids[0], farOptions), (ids[1], nearOptions)], progress: progress)
    }

    /// Los mapas de la navegación.
    static let navigationStyles: [StyleURI] = [.standardSatellite, .outdoors]

    /// Bytes guardados de una ruta descargada (nil si falta alguna de sus zonas o está a medias).
    func plannedRouteSize(id: String) async -> UInt64? {
        var total: UInt64 = 0
        for regionId in Self.plannedRegionIds(id) {
            let region: TileRegion? = await withCheckedContinuation { continuation in
                TileStore.default.tileRegion(forId: regionId) { result in
                    continuation.resume(returning: try? result.get())
                }
            }
            guard let region, region.completedResourceCount >= region.requiredResourceCount else { return nil }
            total += region.completedResourceSize
        }
        return total
    }

    func removePlannedRoute(id: String) {
        for regionId in Self.plannedRegionIds(id) { TileStore.default.removeTileRegion(forId: regionId) }
    }

    private func plannedDescriptor(_ style: StyleURI, zoom: ClosedRange<UInt8>) -> TilesetDescriptor {
        offline.createTilesetDescriptor(for: TilesetDescriptorOptions(
            styleURI: style,
            zoomRange: zoom,
            tilesets: ["mapbox://mapbox.mapbox-terrain-dem-v1"]
        ))
    }

    /// El paquete de un estilo (sin él, el mapa no abre sin red aunque estén las teselas).
    private func loadStylePack(_ style: StyleURI) async {
        guard let options = StylePackLoadOptions(glyphsRasterizationMode: .ideographsRasterizedLocally, metadata: ["sarrio": "style"], acceptExpired: true)
        else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let cancelable = offline.loadStylePack(for: style, loadOptions: options) { _ in continuation.resume() }
            cancelables.append(cancelable)
        }
    }

    /// Apunta la ruta como la más reciente y borra el mapa de las que pasan de `maxRoutes`.
    private func remember(route activityId: String) {
        let defaults = UserDefaults.standard
        var routes = (defaults.stringArray(forKey: Self.routesKey) ?? []).filter { $0 != activityId }
        routes.insert(activityId, at: 0)
        for old in routes.dropFirst(Self.maxRoutes) {
            TileStore.default.removeTileRegion(forId: "sarrio-route-\(old)-far")
            TileStore.default.removeTileRegion(forId: "sarrio-route-\(old)-near")
        }
        defaults.set(Array(routes.prefix(Self.maxRoutes)), forKey: Self.routesKey)
    }

    /// La caja de los puntos con `margin` metros alrededor.
    private static func box(around points: [CLLocationCoordinate2D], margin: Double) -> Polygon {
        var minLat = points[0].latitude, maxLat = minLat, minLon = points[0].longitude, maxLon = minLon
        for p in points {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let dLat = margin / 111_320
        let dLon = margin / (111_320 * max(cos((minLat + maxLat) / 2 * .pi / 180), 0.01))
        let sw = CLLocationCoordinate2D(latitude: minLat - dLat, longitude: minLon - dLon)
        let ne = CLLocationCoordinate2D(latitude: maxLat + dLat, longitude: maxLon + dLon)
        return Polygon([[
            sw, CLLocationCoordinate2D(latitude: sw.latitude, longitude: ne.longitude), ne,
            CLLocationCoordinate2D(latitude: ne.latitude, longitude: sw.longitude), sw,
        ]])
    }

    /// Un pasillo a lo largo de la ruta: cuadrados de 2,4 km cada ~1 km (se solapan).
    private static func corridor(along points: [CLLocationCoordinate2D]) -> MultiPolygon {
        var squares: [Polygon] = []
        var last: CLLocation?
        for p in points {
            let here = CLLocation(latitude: p.latitude, longitude: p.longitude)
            if let last, here.distance(from: last) < 1_000 { continue }
            squares.append(square(around: p, meters: 1_200))
            last = here
        }
        if let end = points.last { squares.append(square(around: end, meters: 1_200)) }
        return MultiPolygon(squares)
    }

    private static func square(around center: CLLocationCoordinate2D, meters: Double) -> Polygon {
        let dLat = meters / 111_320
        let dLon = meters / (111_320 * max(cos(center.latitude * .pi / 180), 0.01))
        let sw = CLLocationCoordinate2D(latitude: center.latitude - dLat, longitude: center.longitude - dLon)
        let ne = CLLocationCoordinate2D(latitude: center.latitude + dLat, longitude: center.longitude + dLon)
        return Polygon([[
            sw, CLLocationCoordinate2D(latitude: sw.latitude, longitude: ne.longitude), ne,
            CLLocationCoordinate2D(latitude: ne.latitude, longitude: sw.longitude), sw,
        ]])
    }
}

/// Varias descargas de zonas a la vez: su progreso conjunto, cuándo han terminado todas y cómo
/// cancelarlas (los avisos de TileStore llegan desde otros hilos).
private final class RegionLoads: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Int
    private var allOK = true
    private var parts: [String: (done: UInt64, total: UInt64)] = [:]
    private var cancelables: [Cancelable] = []
    private var cancelled = false
    var continuation: CheckedContinuation<Bool, Never>?

    init(count: Int) { pending = count }

    func add(_ c: Cancelable) {
        lock.lock(); defer { lock.unlock() }
        if cancelled { c.cancel() } else { cancelables.append(c) }
    }

    /// Apunta el progreso de una zona y devuelve el conjunto (0…1).
    func progress(_ id: String, done: UInt64, total: UInt64) -> Double {
        lock.lock(); defer { lock.unlock() }
        parts[id] = (done, total)
        let all = parts.values.reduce(UInt64(0)) { $0 + $1.total }
        guard all > 0 else { return 0 }
        return min(1, Double(parts.values.reduce(UInt64(0)) { $0 + $1.done }) / Double(all))
    }

    func finish(ok: Bool) {
        lock.lock()
        pending -= 1
        allOK = allOK && ok
        let done = pending == 0 ? continuation : nil
        if pending == 0 { continuation = nil }
        let result = allOK
        lock.unlock()
        done?.resume(returning: result)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let all = cancelables
        lock.unlock()
        for c in all { c.cancel() }
    }
}
