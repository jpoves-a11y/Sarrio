import Foundation
import Testing
@testable import SarrioKit

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct InflateTests {
    @Test func inflatesFixedHuffmanBlock() throws {
        let raw = Data([75, 46, 205, 77, 42, 74, 85, 72, 70, 161, 18, 139, 50, 139, 75, 18, 1])
        #expect(String(decoding: try Inflate.inflate(raw), as: UTF8.self) == "cumbre cumbre cumbre arista")
    }

    @Test func gunzipsDynamicAndStoredBlocks() throws {
        let expected = try fixture("inflate.txt")
        #expect(try Inflate.gunzip(fixture("inflate-l9.txt.gz")) == expected)
        #expect(try Inflate.gunzip(fixture("inflate-l0.txt.gz")) == expected)
    }

    @Test func rejectsCorruptData() throws {
        var gz = try fixture("inflate-l9.txt.gz")
        gz[gz.count - 6] ^= 0xFF // CRC
        #expect(throws: Inflate.Error.checksumMismatch) { try Inflate.gunzip(gz) }
        #expect(throws: Inflate.Error.notGzip) { try Inflate.gunzip(Data("hola, esto no es gzip".utf8)) }
        #expect(throws: (any Error).self) { try Inflate.inflate(Data([0xFF, 0xFF, 0xFF])) }
    }
}

@Suite struct ZipArchiveTests {
    @Test func listsAndReadsEntries() throws {
        let zip = try ZipArchive(data: fixture("strava-export.zip"))
        #expect(zip.entries.map(\.path) == ["activities.csv", "activities/", "activities/111.gpx.gz", "activities/222.tcx", "media/foto.jpg"])
        let stored = try #require(zip.entry("activities/111.gpx.gz"))
        #expect(stored.method == 0)
        #expect(try Inflate.gunzip(zip.data(for: stored)) == fixture("aneto.gpx"))
    }

    @Test func readsFromDisk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sarrio-\(UUID().uuidString).zip")
        try fixture("strava-export.zip").write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let zip = try ZipArchive(url: url)
        let csv = try zip.data(for: #require(zip.entry("activities.csv")))
        #expect(String(decoding: csv, as: UTF8.self).contains("Aneto por La Besurta"))
    }

    @Test func rejectsNonZip() throws {
        #expect(throws: ZipArchive.Error.notZip) { try ZipArchive(data: fixture("aneto.gpx")) }
        #expect(throws: ZipArchive.Error.notZip) { try ZipArchive(data: Data()) }
    }
}

@Suite struct StravaExportTests {
    @Test func readsActivitiesFromCSV() throws {
        let export = try StravaExport(archive: ZipArchive(data: fixture("strava-export.zip")))
        // Sin archivo (pesas) o con el archivo ausente del ZIP: fuera
        #expect(export.activities.map(\.id) == ["111", "222"])
        let hike = export.activities[0]
        #expect(hike.name == "Aneto por La Besurta")
        #expect(hike.sport == .hiking)
        #expect(export.activities[1].sport == .running)
    }

    @Test func decompressesAndParsesTracks() throws {
        let export = try StravaExport(archive: ZipArchive(data: fixture("strava-export.zip")))
        let gpx = try export.track(for: export.activities[0])
        #expect(gpx.format == .gpx)
        #expect(try TrackFile.parse(data: gpx.data, format: gpx.format).points.count >= 4)
        // El TCX trae espacios antes de <?xml: se quitan para que se pueda leer
        let tcx = try export.track(for: export.activities[1])
        #expect(tcx.format == .tcx)
        #expect(try TrackFile.parse(data: tcx.data, format: tcx.format).points.count == 2)
    }

    @Test func fallsBackToLooseTrackFiles() throws {
        let export = try StravaExport(archive: ZipArchive(data: fixture("loose-files.zip")))
        #expect(export.activities.map(\.path) == ["Mis rutas/aneto.gpx"])
    }

    @Test func rejectsZipWithoutActivities() throws {
        let zip = try ZipArchive(data: fixture("no-activities.zip"))
        #expect(throws: StravaExport.Error.notStravaExport) { try StravaExport(archive: zip) }
        #expect(StravaExport.trackFormat(of: "activities/1.fit.gz") == .fit)
        #expect(StravaExport.trackFormat(of: "notas.txt") == nil)
    }

    @Test func parsesQuotedCSV() {
        let rows = StravaExport.parseCSV("\u{FEFF}a,b,c\n1,\"x, \"\"y\"\"\nz\",3\r\n\n")
        #expect(rows == [["a", "b", "c"], ["1", "x, \"y\"\nz", "3"]])
    }

    @Test func findsColumnsInSpanishOrByPosition() {
        let spanish = "ID de la actividad,Fecha de la actividad,Nombre de la actividad,Tipo de actividad,Nombre del archivo\n9,hoy,Monte Perdido,Senderismo,activities/9.fit.gz\n"
        #expect(StravaExport.rows(csv: spanish) == [.init(id: "9", name: "Monte Perdido", type: "Senderismo", filename: "activities/9.fit.gz")])
        // Cabeceras desconocidas: posiciones de Strava y la columna cuyos valores parecen archivos
        let unknown = "a,b,c,d,e\n7,ayer,Bisaurín,Wandern,activities/7.gpx\n"
        #expect(StravaExport.rows(csv: unknown) == [.init(id: "7", name: "Bisaurín", type: "Wandern", filename: "activities/7.gpx")])
    }

    @Test func mapsStravaTypes() {
        let cases: [(String, SportType)] = [
            ("Hike", .hiking), ("Trail Run", .trailRunning), ("Run", .running), ("Walk", .walking),
            ("Ride", .cycling), ("Mountain Bike Ride", .cycling), ("Backcountry Ski", .backcountrySkiing),
            ("Alpine Ski", .skiing), ("Snowshoe", .snowshoeing), ("Rock Climbing", .climbing),
            ("Senderismo", .hiking), ("Carrera por montaña", .trailRunning), ("Bicicleta de montaña", .cycling),
            ("Esquí de travesía", .backcountrySkiing), ("Raquetas de nieve", .snowshoeing), ("Weight Training", .other),
        ]
        for (type, sport) in cases { #expect(SportType(stravaType: type) == sport, "\(type)") }
    }
}
