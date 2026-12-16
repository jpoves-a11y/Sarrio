import CoreGraphics
import Foundation
import ImageIO
import SarrioKit

/// El relieve alrededor de un punto para «Picos a la vista»: teselas Terrarium de los Terrain Tiles
/// abiertos de AWS (Mapzen: SRTM, GMTED2010, ETOPO1, EU-DEM de Copernicus y otros), gratis y sin
/// clave. Se guardan en el iPhone: en el monte no suele haber cobertura, así que lo ya descargado
/// sirve después sin red.
///
/// Dos niveles: cerca (12 km) con unos 30 m por píxel y lejos (80 km) con unos 110 m: de cerca se
/// nota el detalle; de lejos basta para saber qué tapa a qué. Unos 4-6 MB por zona.
enum TerrainTileStore {
    static let nearZoom = 12
    static let farZoom = 10
    static let nearRadius = 12_000.0
    static let farRadius = 80_000.0

    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appending(path: "terrain-tiles", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// El relieve de la zona, descargando lo que falte (6 a la vez). `progress` va de 0 a 1. Sin red
    /// y sin nada guardado, `ElevationModel.empty`.
    static func model(around lat: Double, lon: Double, progress: @escaping @Sendable (Double) -> Void) async -> ElevationModel {
        let keys = WebMercator.tiles(around: lat, lon: lon, radius: nearRadius, zoom: nearZoom).map { (nearZoom, $0.x, $0.y) }
            + WebMercator.tiles(around: lat, lon: lon, radius: farRadius, zoom: farZoom).map { (farZoom, $0.x, $0.y) }
        let total = keys.count
        var tiles: [ElevationTile] = []
        await withTaskGroup(of: ElevationTile?.self) { group in
            var index = 0, done = 0
            while index < min(6, keys.count) {
                let key = keys[index]
                group.addTask { await tile(zoom: key.0, x: key.1, y: key.2) }
                index += 1
            }
            while let result = await group.next() {
                done += 1
                if let result { tiles.append(result) }
                progress(Double(done) / Double(max(1, total)))
                if index < keys.count {
                    let key = keys[index]
                    group.addTask { await tile(zoom: key.0, x: key.1, y: key.2) }
                    index += 1
                }
            }
        }
        let mosaics = [nearZoom, farZoom].compactMap { zoom in ElevationMosaic(tiles: tiles.filter { $0.zoom == zoom }) }
        return ElevationModel(mosaics: mosaics)
    }

    /// Solo el relieve cercano (unos 30 m por píxel) en un radio: para el perfil de una ruta trazada.
    /// `progress` cuenta las teselas listas de las que hacen falta.
    static func model(around lat: Double, lon: Double, radius: Double,
                      progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil) async -> ElevationModel {
        let keys = WebMercator.tiles(around: lat, lon: lon, radius: radius, zoom: nearZoom)
        var tiles: [ElevationTile] = []
        await withTaskGroup(of: ElevationTile?.self) { group in
            var index = 0, done = 0
            while index < min(6, keys.count) {
                let key = keys[index]
                group.addTask { await tile(zoom: nearZoom, x: key.x, y: key.y) }
                index += 1
            }
            while let result = await group.next() {
                done += 1
                progress?(done, keys.count)
                if let result { tiles.append(result) }
                if index < keys.count {
                    let key = keys[index]
                    group.addTask { await tile(zoom: nearZoom, x: key.x, y: key.y) }
                    index += 1
                }
            }
        }
        return ElevationModel(mosaics: ElevationMosaic(tiles: tiles).map { [$0] } ?? [])
    }

    /// Una tesela: del iPhone si ya estaba, si no de la red (y se guarda).
    static func tile(zoom: Int, x: Int, y: Int) async -> ElevationTile? {
        let file = directory.appending(path: "\(zoom)-\(x)-\(y).png")
        if let data = try? Data(contentsOf: file), let tile = decode(data, zoom: zoom, x: x, y: y) { return tile }
        guard let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(zoom)/\(x)/\(y).png") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let tile = decode(data, zoom: zoom, x: x, y: y) else { return nil }
        try? data.write(to: file, options: .atomic)
        return tile
    }

    /// PNG → alturas. Se leen los bytes tal cual (sin gestión de color: los colores son alturas
    /// codificadas y cualquier corrección las estropearía).
    static func decode(_ data: Data, zoom: Int, x: Int, y: Int) -> ElevationTile? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == image.height, image.width > 0 else { return nil }
        guard let rgb = rawRGB(image) ?? drawnRGB(image) else { return nil }
        return ElevationTile.terrarium(zoom: zoom, x: x, y: y, size: image.width, rgb: rgb)
    }

    /// Los píxeles RGB del PNG decodificado, sin pasar por ningún contexto de color.
    private static func rawRGB(_ image: CGImage) -> [UInt8]? {
        guard image.bitsPerComponent == 8, image.colorSpace?.model == .rgb,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let bytesPerPixel = image.bitsPerPixel / 8
        guard bytesPerPixel == 3 || bytesPerPixel == 4 else { return nil }
        var r = 0, g = 1, b = 2
        if bytesPerPixel == 4 {
            let alpha = image.alphaInfo
            let alphaFirst = alpha == .first || alpha == .premultipliedFirst || alpha == .noneSkipFirst
            // En little-endian el entero de 32 bits queda al revés en memoria
            let order = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue)
            if order == .byteOrder32Little {
                (r, g, b) = alphaFirst ? (2, 1, 0) : (3, 2, 1)
            } else if alphaFirst {
                (r, g, b) = (1, 2, 3)
            }
        }
        let size = image.width, stride = image.bytesPerRow
        guard CFDataGetLength(data) >= stride * size else { return nil }
        var rgb = [UInt8](repeating: 0, count: size * size * 3)
        for row in 0..<size {
            for col in 0..<size {
                let p = row * stride + col * bytesPerPixel, q = (row * size + col) * 3
                rgb[q] = bytes[p + r]
                rgb[q + 1] = bytes[p + g]
                rgb[q + 2] = bytes[p + b]
            }
        }
        return rgb
    }

    /// Para formatos raros (paleta): se pinta en un contexto RGB del dispositivo.
    private static func drawnRGB(_ image: CGImage) -> [UInt8]? {
        let size = image.width
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var rgb = [UInt8](repeating: 0, count: size * size * 3)
        for i in 0..<(size * size) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return rgb
    }
}

extension PeakPackStore {
    /// Todos los picos con nombre a menos de `radius` metros (de la copia de la app o del servidor).
    func peaks(around lat: Double, lon: Double, radius: Double) async -> [Peak] {
        guard let box = BoundingBox(points: [TrackPoint(latitude: lat, longitude: lon)])?.expanded(byMeters: radius) else { return [] }
        var result: [Peak] = []
        for cell in Geo.geohashCells(covering: box, precision: 4) {
            result += (try? await peaks(in: cell)) ?? []
        }
        return result.filter { Geo.distance(lat, lon, $0.lat, $0.lon) <= radius }
    }
}
