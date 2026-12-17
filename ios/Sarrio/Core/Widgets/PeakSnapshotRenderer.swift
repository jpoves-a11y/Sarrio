import MapboxMaps
import SarrioKit
import UIKit

/// Las vistas 3D de una cima para el widget: el mismo mapa que el héroe de Cumbres (satélite al
/// máximo detalle de cerca y relieve 3D, `MapDecor`), pintado fuera de pantalla con el Snapshotter de
/// Mapbox al tamaño del widget mediano más grande a 3× (1092 × 510 px), una por rumbo alrededor de
/// la cima. El pequeño usa el centro de la misma imagen, también a su tamaño exacto.
@MainActor
enum PeakSnapshotRenderer {
    /// El widget mediano del iPhone más grande, en puntos.
    static let size = CGSize(width: 364, height: 170)
    /// Ocho rumbos alrededor de la cima: uno por hora en el widget.
    static let bearings: [Double] = [200, 245, 290, 335, 20, 65, 110, 155]
    /// La cima queda a esta altura de la imagen (deja abajo sitio para el nombre y las cifras).
    static let summitHeight = 0.34

    static func render(lat: Double, lon: Double) async -> [UIImage] {
        let shooter = PeakShooter(size: size)
        guard await shooter.loadStyle(MapLook.current) else { return [] }
        var images: [UIImage] = []
        // La cima en `summitHeight`: el centro de la cámara sube con el margen de abajo
        let bottom = size.height * (1 - 2 * summitHeight)
        for bearing in bearings {
            let camera = CameraOptions(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                       padding: UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0),
                                       zoom: 13.3, bearing: bearing, pitch: 63)
            if let image = await shooter.shot(camera) { images.append(image) }
        }
        return images
    }
}

/// Un Snapshotter con el estilo del mapa elegido y sus adornos, que hace las fotos de una en una.
@MainActor
private final class PeakShooter {
    private let snapshotter: Snapshotter
    private var styleToken: AnyCancelable?
    private var waiting: CheckedContinuation<Bool, Never>?
    private var shooting: CheckedContinuation<UIImage?, Never>?
    /// La foto en curso (el corte por tiempo de una foto anterior no toca la siguiente).
    private var shotNumber = 0

    init(size: CGSize) {
        // Sin logo ni créditos dentro de la imagen: el widget pone los suyos
        snapshotter = Snapshotter(options: MapSnapshotOptions(size: size, pixelRatio: 3, showsLogo: false, showsAttribution: false))
    }

    func loadStyle(_ look: MapLook) async -> Bool {
        await withCheckedContinuation { continuation in
            waiting = continuation
            styleToken = snapshotter.onStyleLoaded.observeNext { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    MapDecor.prepare(self.snapshotter, look: look, detail: true)
                    // Limpia: sin nombres ni iconos del mapa (la portada y el widget ponen los suyos)
                    for layer in self.snapshotter.allLayerIdentifiers where layer.type == .symbol {
                        try? self.snapshotter.setLayerProperty(for: layer.id, property: "visibility", value: "none")
                    }
                    self.finishStyle(true)
                }
            }
            snapshotter.styleURI = look.styleURI
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                self?.finishStyle(false)
            }
        }
    }

    func shot(_ camera: CameraOptions) async -> UIImage? {
        snapshotter.setCamera(to: camera)
        shotNumber += 1
        let number = shotNumber
        return await withCheckedContinuation { continuation in
            shooting = continuation
            snapshotter.start(overlayHandler: nil) { [weak self] result in
                MainActor.assumeIsolated { self?.finishShot(try? result.get()) }
            }
            // Sin red, las teselas no llegan: se corta para no quedarse esperando
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self, self.shotNumber == number, self.shooting != nil else { return }
                self.snapshotter.cancel()
                self.finishShot(nil)
            }
        }
    }

    private func finishStyle(_ ok: Bool) {
        waiting?.resume(returning: ok)
        waiting = nil
    }

    private func finishShot(_ image: UIImage?) {
        shooting?.resume(returning: image)
        shooting = nil
    }
}
