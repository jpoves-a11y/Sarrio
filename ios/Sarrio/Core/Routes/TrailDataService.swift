import Foundation
import SarrioKit

/// Cómo va la descarga de los senderos, para la barra del diseñador.
enum TrailDownloadProgress: Sendable, Equatable {
    /// Esperando a que el servidor conteste: con sus servidores llenos, Overpass hace cola (cerca de
    /// un minuto) antes de mandar nada.
    case waiting(since: Date)
    /// Todos los servidores estaban saturados: se vuelve a probar en `at`.
    case retrying(at: Date, attempt: Int)
    /// Llegando: lo recibido y el total, calculado con los recuentos del principio de la respuesta.
    case downloading(received: Int64, expected: Int64?)
}

/// Los senderos de OpenStreetMap de una zona (con sus rutas señalizadas, aparcamientos, fuentes,
/// refugios y miradores), de la API pública Overpass (gratis, sin clave).
///
/// - Se guardan en el iPhone por teselas (`TrailTile`) 14 días: lo ya descargado no se vuelve a pedir
///   (y sirve sin cobertura), y lo que falta va en una sola consulta, porque cada consulta espera su
///   turno en el servidor.
/// - Se pregunta a los dos servidores a la vez y vale la primera respuesta buena; si fallan los dos, se
///   vuelve a probar esperando cada vez más (como piden en Overpass), unos tres minutos como mucho.
enum TrailDataService {
    enum Failure: LocalizedError {
        case offline
        case busy
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .offline: "Sin conexión a internet: no se pueden descargar los senderos de esta zona. Las zonas que ya abriste siguen guardadas en el iPhone."
            case .busy: "Los servidores de OpenStreetMap están saturados y no han contestado. Vuelve a intentarlo en un rato: lo que ya se descargó queda guardado."
            case .tooLarge: "La ruta abarca demasiada zona. Elige una salida más cerca de las cimas."
            }
        }
    }

    private struct Server: Sendable {
        var url: URL
        /// Segundos sin recibir nada antes de darlo por perdido.
        var patience: TimeInterval
        /// Intentos seguidos en cada vuelta y espera entre ellos.
        var tries: Int
        var gap: TimeInterval
    }

    /// Se pregunta a los dos a la vez y vale la primera respuesta buena (la otra se cancela).
    private static let servers = [
        // Contesta en unos segundos cuando le toca uno de sus nodos buenos; los rotos fallan al momento
        // con una página de error: se vuelve a probar enseguida
        Server(url: URL(string: "https://overpass.private.coffee/api/interpreter")!, patience: 25, tries: 4, gap: 1.5),
        // El principal: datos al día, pero con los servidores llenos hace esperar cerca de un minuto. No
        // se cancela mientras el otro reintenta: no pierde su sitio en la cola
        Server(url: URL(string: "https://overpass-api.de/api/interpreter")!, patience: 110, tries: 1, gap: 0),
    ]
    /// Lado máximo de la zona (grados): unos 40 km.
    private static let maxSpan = 0.36
    private static let cacheLifetime: TimeInterval = 14 * 86_400
    /// Tiempo para empezar otra vuelta de intentos (con los servidores llenos, a veces hacen falta
    /// ocho o nueve intentos).
    private static let retryBudget: TimeInterval = 180

    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // v3: por teselas (las copias de antes eran por caja y no se reaprovechaban)
        let dir = caches.appending(path: "trails-v3", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Los senderos de la zona: lo guardado y, en una consulta, lo que falte.
    static func trails(in area: TrailBox, progress: @escaping @Sendable (TrailDownloadProgress) -> Void) async throws -> TrailData {
        guard area.span <= maxSpan else { throw Failure.tooLarge }
        let tiles = TrailTile.covering(area)
        let now = Date()
        var index = TileIndex.load(from: directory)
        let missing = Set(tiles.filter { !index.isFresh($0, now: now, lifetime: cacheLifetime, in: directory) })

        var decoded: [String: TrailData] = [:]
        var failure: Error?
        if !missing.isEmpty {
            do {
                let (raw, data) = try await download(TrailTile.rectangles(missing), progress: progress)
                let name = UUID().uuidString + ".json"
                try raw.write(to: directory.appending(path: name), options: .atomic)
                index = TileIndex.load(from: directory)
                for tile in missing { index.entries[tile.key] = .init(file: name, date: now) }
                index.save(in: directory)
                decoded[name] = data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
            }
        }

        // Los ficheros que cubren la zona; sin red, también los de hace más de 14 días
        var files: [String] = []
        for tile in tiles {
            guard let entry = index.entries[tile.key], FileManager.default.fileExists(atPath: directory.appending(path: entry.file).path()) else {
                throw failure ?? Failure.busy
            }
            if !files.contains(entry.file) { files.append(entry.file) }
        }
        var parts: [TrailData] = []
        for file in files {
            if let data = decoded[file] {
                parts.append(data)
            } else if let raw = try? Data(contentsOf: directory.appending(path: file)), let data = try? OverpassTrails.decode(raw) {
                parts.append(data)
            } else {
                // Una copia estropeada: fuera, y que se vuelva a pedir
                index.entries = index.entries.filter { $0.value.file != file }
                index.save(in: directory)
                throw failure ?? Failure.busy
            }
        }
        return TrailData.merged(parts)
    }

    // MARK: - Descarga

    /// Una consulta: los dos servidores a la vez y, si fallan los dos, otra vuelta esperando cada vez más.
    private static func download(_ boxes: [TrailBox], progress: @escaping @Sendable (TrailDownloadProgress) -> Void) async throws -> (Data, TrailData) {
        let query = OverpassTrails.query(boxes: boxes)
        // Formulario: todo lo que no sea letra o número, codificado (la consulta lleva = ; [ ] " …)
        let body = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")).utf8)
        let started = Date()
        var pause: TimeInterval = 2
        var attempt = 1
        while true {
            try Task.checkCancellation()
            progress(.waiting(since: started))
            if let won = try await race(body: body, progress: progress) { return won }
            // Los dos ocupados o rotos: otra vuelta, esperando cada vez más
            guard Date().timeIntervalSince(started) < retryBudget else { throw Failure.busy }
            attempt += 1
            progress(.retrying(at: Date().addingTimeInterval(pause), attempt: attempt))
            try await Task.sleep(for: .seconds(pause))
            pause = min(pause * 2, 12)
        }
    }

    /// Una vuelta: la consulta a los dos servidores a la vez. Vale la primera respuesta buena (JSON de
    /// Overpass sin errores dentro) y la otra se cancela. nil si ninguno ha contestado bien.
    private static func race(body: Data, progress: @escaping @Sendable (TrailDownloadProgress) -> Void) async throws -> (Data, TrailData)? {
        // Solo se enseña lo que llega de uno (el primero que empieza a mandar datos)
        let reporter = Reporter()
        return try await withThrowingTaskGroup(of: (Data, TrailData)?.self) { group in
            for server in servers {
                group.addTask {
                    for attempt in 0 ..< server.tries {
                        try Task.checkCancellation()
                        do {
                            let raw = try await OverpassDownload.data(body: body, server: server.url, patience: server.patience) { received, expected in
                                if reporter.claim(server.url) { progress(.downloading(received: received, expected: expected)) }
                            }
                            // Overpass avisa de los fallos dentro de la respuesta (tiempo agotado, memoria)
                            return (raw, try OverpassTrails.decode(raw))
                        } catch let error as URLError where [URLError.Code.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(error.code) {
                            throw Failure.offline
                        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                            throw CancellationError()
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // Un nodo roto, saturado, la respuesta a medias…: otra vez (si le quedan intentos)
                            reporter.release(server.url)
                            if attempt < server.tries - 1 { try await Task.sleep(for: .seconds(server.gap)) }
                        }
                    }
                    return nil
                }
            }
            do {
                while let result = try await group.next() {
                    if let result {
                        // El que no ha ganado, fuera
                        group.cancelAll()
                        return result
                    }
                }
                return nil
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    /// Qué servidor enseña su progreso (el primero que manda datos).
    private final class Reporter: @unchecked Sendable {
        private let lock = NSLock()
        private var owner: URL?

        func claim(_ url: URL) -> Bool {
            lock.withLock {
                if owner == nil { owner = url }
                return owner == url
            }
        }

        func release(_ url: URL) {
            lock.withLock { if owner == url { owner = nil } }
        }
    }

    // MARK: - Índice de la copia

    /// Qué fichero tiene cada tesela y de cuándo es.
    private struct TileIndex: Codable {
        struct Entry: Codable {
            var file: String
            var date: Date
        }

        var entries: [String: Entry] = [:]

        static func load(from directory: URL) -> TileIndex {
            guard let data = try? Data(contentsOf: directory.appending(path: "index.json")),
                  let index = try? JSONDecoder().decode(TileIndex.self, from: data) else { return TileIndex() }
            return index
        }

        func isFresh(_ tile: TrailTile, now: Date, lifetime: TimeInterval, in directory: URL) -> Bool {
            guard let entry = entries[tile.key], now.timeIntervalSince(entry.date) < lifetime else { return false }
            return FileManager.default.fileExists(atPath: directory.appending(path: entry.file).path())
        }

        /// Guarda el índice y borra los ficheros que ya no usa ninguna tesela (con más de un día: uno
        /// recién bajado puede estar a punto de apuntarse).
        func save(in directory: URL) {
            if let data = try? JSONEncoder().encode(self) {
                try? data.write(to: directory.appending(path: "index.json"), options: .atomic)
            }
            let used = Set(entries.values.map(\.file))
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            for file in files where file.pathExtension == "json" && file.lastPathComponent != "index.json" && !used.contains(file.lastPathComponent) {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(modified) > 86_400 { try? fm.removeItem(at: file) }
            }
        }
    }
}

/// Una consulta a Overpass que avisa de lo que va llegando: bytes recibidos y, en cuanto llegan los
/// recuentos del principio, el total (`OverpassTrails.expectedSize`). `URLSession.data(for:)` no
/// cuenta lo que llega, así que va con un delegado.
private final class OverpassDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Una respuesta que no es la de Overpass: un error del servidor (saturado, un nodo roto…).
    struct Rejected: Error {
        var status: Int
    }

    private let lock = NSLock()
    private var buffer = Data()
    private var expected: Int64?
    private var lookedForSize = false
    private var lastReport = Date.distantPast
    private var continuation: CheckedContinuation<Data, Error>?
    private let onProgress: @Sendable (Int64, Int64?) -> Void

    private init(onProgress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.onProgress = onProgress
    }

    static func data(body: Data, server: URL, patience: TimeInterval,
                     onProgress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> Data {
        var request = URLRequest(url: server)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Overpass pide que las apps se identifiquen
        request.setValue("Sarrio (iOS; diseñador de rutas)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = patience
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = patience
        configuration.timeoutIntervalForResource = 300
        let download = OverpassDownload(onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.lock.withLock { download.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Una página de error (un nodo roto, saturado) no cuenta como descarga
        let isOverpass = (dataTask.response as? HTTPURLResponse).map { $0.statusCode == 200 && $0.mimeType == "application/json" } ?? false
        let report: (Int64, Int64?)? = lock.withLock {
            buffer.append(data)
            // Los recuentos van en los primeros cientos de bytes
            if !lookedForSize, buffer.count >= 256 {
                expected = OverpassTrails.expectedSize(prefix: buffer)
                lookedForSize = expected != nil || buffer.count > 16_384
            }
            guard isOverpass, Date().timeIntervalSince(lastReport) > 0.12 else { return nil }
            lastReport = Date()
            return (Int64(buffer.count), expected)
        }
        if let report { onProgress(report.0, report.1) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, data, expected) = lock.withLock { () -> (CheckedContinuation<Data, Error>?, Data, Int64?) in
            defer { self.continuation = nil }
            return (self.continuation, buffer, self.expected)
        }
        if let error {
            continuation?.resume(throwing: error)
            return
        }
        let http = task.response as? HTTPURLResponse
        // Un nodo roto contesta 200 con una página de error: solo vale el JSON
        guard let http, http.statusCode == 200, http.mimeType == "application/json" else {
            continuation?.resume(throwing: Rejected(status: http?.statusCode ?? 0))
            return
        }
        onProgress(Int64(data.count), expected)
        continuation?.resume(returning: data)
    }
}
