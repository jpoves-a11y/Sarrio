import Foundation

/// La exportación de datos que cada usuario puede descargar de su cuenta de Strava (un ZIP con
/// `activities.csv` y la carpeta `activities/` con un GPX, FIT o TCX por actividad, a menudo en `.gz`).
/// Son los datos del propio usuario, importados por él: no se usa la API de Strava.
public struct StravaExport: Sendable {
    public enum Error: Swift.Error, Equatable {
        /// El ZIP no tiene ni `activities.csv` ni archivos de actividad.
        case notStravaExport
    }

    public struct Activity: Sendable, Equatable, Identifiable {
        /// Id de la actividad en Strava (o la ruta del archivo si el CSV no lo trae).
        public var id: String
        public var name: String?
        /// Tipo tal como lo escribe Strava («Hike», «Trail Run», «Senderismo»…).
        public var type: String?
        /// Ruta del archivo dentro del ZIP.
        public var path: String

        public var sport: SportType? { type.map(SportType.init(stravaType:)) }
    }

    public let activities: [Activity]
    private let archive: ZipArchive

    public init(archive: ZipArchive) throws {
        self.archive = archive
        let files = archive.entries.filter { !$0.isDirectory && Self.trackFormat(of: $0.path) != nil }
        // El CSV puede estar en la raíz o dentro de una carpeta (si el usuario volvió a comprimirla)
        let csvEntry = archive.entries
            .filter { $0.path == "activities.csv" || $0.path.hasSuffix("/activities.csv") }
            .min { $0.path.count < $1.path.count }

        var activities: [Activity] = []
        if let csvEntry, let csv = try? archive.data(for: csvEntry) {
            let root = String(csvEntry.path.dropLast("activities.csv".count))
            let byPath = Set(files.map(\.path))
            let byName = Dictionary(files.map { (($0.path as NSString).lastPathComponent, $0.path) }, uniquingKeysWith: { a, _ in a })
            for row in Self.rows(csv: String(decoding: csv, as: UTF8.self)) {
                let path = byPath.contains(root + row.filename) ? root + row.filename : byName[(row.filename as NSString).lastPathComponent]
                guard let path else { continue }
                activities.append(Activity(id: row.id ?? path, name: row.name, type: row.type, path: path))
            }
        }
        if activities.isEmpty {
            // Sin CSV (o sin filas útiles): todos los archivos de actividad del ZIP
            activities = files.map { Activity(id: $0.path, name: nil, type: nil, path: $0.path) }
        }
        guard !activities.isEmpty else { throw Error.notStravaExport }
        self.activities = activities
    }

    /// El archivo de una actividad, ya descomprimido, y su formato.
    public func track(for activity: Activity) throws -> (data: Data, format: TrackFileFormat?) {
        guard let entry = archive.entry(activity.path) else { throw ZipArchive.Error.corrupt }
        var data = try archive.data(for: entry)
        if activity.path.lowercased().hasSuffix(".gz") || Inflate.isGzip(data) { data = try Inflate.gunzip(data) }
        let format = Self.trackFormat(of: activity.path)
        // Los TCX y GPX de Strava a veces llevan espacios antes de `<?xml`, y XMLParser los rechaza
        if format != .fit, let first = data.firstIndex(where: { !($0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D) }), first > data.startIndex {
            data = data.subdata(in: first ..< data.endIndex)
        }
        return (data, format)
    }

    /// `activities/123.fit.gz` → `.fit`.
    static func trackFormat(of path: String) -> TrackFileFormat? {
        var name = (path as NSString).lastPathComponent.lowercased()
        if name.hasSuffix(".gz") { name = String(name.dropLast(3)) }
        return TrackFileFormat(fileExtension: (name as NSString).pathExtension)
    }

    // MARK: - activities.csv

    struct Row: Equatable {
        var id: String?
        var name: String?
        var type: String?
        var filename: String
    }

    /// Filas de `activities.csv` con archivo. Las columnas se buscan por nombre (en inglés o
    /// español); si no se reconocen, se usan las posiciones de Strava (id, fecha, nombre, tipo).
    static func rows(csv: String) -> [Row] {
        let table = parseCSV(csv)
        guard let header = table.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else { return [] }
        let body = table.dropFirst()

        func column(_ names: [String], fallback: Int?) -> Int? {
            header.firstIndex(where: names.contains) ?? fallback.flatMap { $0 < header.count ? $0 : nil }
        }
        let idColumn = column(["activity id", "id de la actividad", "id de actividad"], fallback: 0)
        let nameColumn = column(["activity name", "nombre de la actividad", "nombre de actividad"], fallback: 2)
        let typeColumn = column(["activity type", "tipo de actividad", "tipo de la actividad"], fallback: 3)
        // El archivo: por nombre de columna o la primera cuyos valores empiezan por «activities/»
        let fileColumn = column(["filename", "nombre del archivo", "nombre de archivo", "archivo"], fallback: nil)
            ?? (0 ..< header.count).first { i in body.contains { i < $0.count && $0[i].hasPrefix("activities/") } }
        guard let fileColumn else { return [] }

        func value(_ row: [String], _ column: Int?) -> String? {
            guard let column, column < row.count else { return nil }
            let text = row[column].trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return body.compactMap { row in
            guard let file = value(row, fileColumn) else { return nil }
            return Row(id: value(row, idColumn), name: value(row, nameColumn), type: value(row, typeColumn), filename: file)
        }
    }

    /// CSV (RFC 4180): comillas, comillas dobles escapadas y saltos de línea dentro de un campo.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = nil

        func next() -> Unicode.Scalar? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }

        while let c = next() {
            if quoted {
                if c == "\"" {
                    if let n = next() {
                        if n == "\"" { field.unicodeScalars.append("\"") } else { quoted = false; pending = n }
                    } else { quoted = false }
                } else {
                    field.unicodeScalars.append(c)
                }
                continue
            }
            switch c {
            case "\"": quoted = true
            case ",": row.append(field); field = ""
            case "\r": break
            case "\n":
                row.append(field)
                field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            case "\u{FEFF}" where field.isEmpty && row.isEmpty && rows.isEmpty: break // BOM
            default: field.unicodeScalars.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

extension SportType {
    /// Tipo de actividad de Strava (en inglés o español): «Hike», «Trail Run», «Backcountry Ski»,
    /// «Mountain Bike Ride», «Senderismo», «Carrera por montaña»…
    public init(stravaType: String) {
        let t = stravaType.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        if has("backcountry", "travesia", "skimo", "ski touring", "esqui de montana") { self = .backcountrySkiing }
        else if has("snowshoe", "raqueta") { self = .snowshoeing }
        else if has("climb", "escalada") { self = .climbing }
        else if has("hike", "hiking", "senderismo", "excursion") { self = .hiking }
        else if has("ride", "bike", "cycl", "bici", "cicl") { self = .cycling }
        else if has("trail", "por montana") { self = .trailRunning }
        else if has("ski", "esqui", "snowboard") { self = .skiing }
        else if has("run", "carrera", "correr") { self = .running }
        else if has("walk", "camin", "paseo") { self = .walking }
        else { self = .other }
    }
}
