import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Capturas de calibración, para afinar «Picos a la vista» con casos reales: la imagen de la cámara tal
/// cual (JPEG a resolución completa, en la orientación del sensor, sin girar) con todo lo necesario para
/// repetir la calibración fuera del iPhone dentro del propio archivo (JSON en el comentario EXIF y en la
/// descripción TIFF): dónde estabas, cómo miraba la cámara (intrínsecos y orientación de ARKit) y lo
/// que se había encajado.
enum PeakFinderCapture {
    struct Info: Encodable, Sendable {
        var version = 1
        var date: Date
        var build: String
        var latitude: Double?
        var longitude: Double?
        var altitude: Double?
        var horizontalAccuracy: Double?
        var verticalAccuracy: Double?
        /// Los ojos con los que se calculó el panorama (relieve o cima, más 1,7 m)
        var observerElevation: Double?
        var compassAccuracy: Double?
        var headingLimit: Double
        var mode: String
        var state: String
        /// Lo dibujado y lo que sabía el filtro (grados), con su incertidumbre
        var heading: Double
        var pitch: Double
        var filterHeading: Double
        var filterPitch: Double
        var headingSigma: Double?
        var pitchSigma: Double?
        /// La cámara: tamaño de la imagen, intrínsecos (3×3 por columnas) y orientación en el mundo de
        /// ARKit (4×4 por columnas; x este, y arriba, −z norte)
        var imageWidth: Int
        var imageHeight: Int
        var intrinsics: [Float]
        var transform: [Float]
        /// De la imagen a la pantalla en vertical (a, b, c, d, tx, ty) y la pantalla
        var displayTransform: [Double]
        var viewportWidth: Double
        var viewportHeight: Double
        var zoom: Double
    }

    /// Guarda la captura en la carpeta temporal y devuelve su archivo.
    static func save(_ buffer: CVPixelBuffer, info: Info) -> URL? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(info), let json = String(data: data, encoding: .utf8) else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = CIContext(options: [.workingColorSpace: sRGB]).createCGImage(image, from: image.extent) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sarrio-calibracion-\(Int(info.date.timeIntervalSince1970)).jpg")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.93,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: json],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: json, kCGImagePropertyTIFFSoftware: "Sarrio"],
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return url
    }
}
