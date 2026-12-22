import MapboxMaps
import SarrioKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Dos dedos orbitan alrededor del punto que tocas, no del centro de la pantalla: el punto entre los
/// dedos se queda quieto, como en Google Earth.
/// - girar los dedos cambia el rumbo;
/// - moverlos juntos arriba o abajo inclina;
/// - pellizcar acerca o aleja hacia ese punto.
///
/// La cuenta es `SarrioKit.PivotOrbit` (la misma que la web con Ctrl + arrastrar), sobre la cámara libre
/// de Mapbox. Sustituye sus gestos de dos dedos (pellizcar, girar e inclinar, que van alrededor del
/// centro); el arrastre con un dedo, los toques y el resto siguen siendo suyos.
final class PivotOrbitGesture: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// Grados por punto al inclinar (como la web).
    private static let pitchPerPoint = 0.4
    private static let maxPitch = 85.0
    /// Más lejos (el globo entero), se gira alrededor del centro, como siempre.
    private static let farZoom: CGFloat = 6

    private struct Pivot {
        var point: GeoPoint
        var altitude: Double
        var screen: CGPoint
    }

    private weak var mapView: MapView?
    private var fingers: [UITouch] = []
    private var start: [CGPoint] = []
    private var last: (a: CGPoint, b: CGPoint)?
    private var pivot: Pivot?
    private var panWasEnabled = true
    private var ring: UIView?

    // MARK: Puesta

    /// Pone el gesto en un mapa (una sola vez) y apaga los de dos dedos de Mapbox.
    @discardableResult
    static func install(on mapView: MapView) -> PivotOrbitGesture {
        if let existing = installed(on: mapView) { return existing }
        let gesture = PivotOrbitGesture(mapView: mapView)
        mapView.addGestureRecognizer(gesture)
        mapView.gestures.options.pinchEnabled = false
        mapView.gestures.options.rotateEnabled = false
        mapView.gestures.options.pitchEnabled = false
        return gesture
    }

    static func installed(on mapView: MapView) -> PivotOrbitGesture? {
        mapView.gestureRecognizers?.compactMap { $0 as? PivotOrbitGesture }.first
    }

    private init(mapView: MapView) {
        self.mapView = mapView
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(handle))
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Dedos

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches where fingers.count < 2 { fingers.append(touch) }
        if fingers.count == 2, state == .possible { start = fingers.map { $0.location(in: view) } }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard fingers.count == 2, start.count == 2 else { return }
        switch state {
        case .possible:
            // Empieza en cuanto uno de los dos dedos se mueve un poco
            let now = fingers.map { $0.location(in: view) }
            if zip(now, start).contains(where: { hypot($0.x - $1.x, $0.y - $1.y) > 6 }) { state = .began }
        case .began, .changed:
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, cancelled: false) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, cancelled: true) }

    private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
        fingers.removeAll { touches.contains($0) }
        switch state {
        case .began, .changed:
            if fingers.count < 2 { state = cancelled ? .cancelled : .ended }
        case .possible:
            if fingers.count < 2 { start = [] }
            if fingers.isEmpty { state = .failed }
        default:
            break
        }
    }

    override func reset() {
        super.reset()
        fingers = []
        start = []
        last = nil
    }

    // MARK: Cámara

    @objc private func handle() {
        guard let mapView else { return }
        switch state {
        case .began:
            begin(in: mapView)
        case .changed:
            update(in: mapView)
        case .ended, .cancelled, .failed:
            end(in: mapView)
        default:
            break
        }
    }

    private func begin(in mapView: MapView) {
        guard start.count == 2 else { return }
        // El mapa es de los dos dedos: el arrastre de Mapbox, fuera mientras tanto
        panWasEnabled = mapView.gestures.options.panEnabled
        mapView.gestures.options.panEnabled = false
        let mid = CGPoint(x: (start[0].x + start[1].x) / 2, y: (start[0].y + start[1].y) / 2)
        let pivot = Self.pivot(at: mid, on: mapView.mapboxMap)
        self.pivot = pivot
        last = (start[0], start[1])
        showRing(at: pivot.screen, in: mapView)
        update(in: mapView)
    }

    private func update(in mapView: MapView) {
        guard let pivot, let last, fingers.count == 2 else { return }
        let a = fingers[0].location(in: mapView), b = fingers[1].location(in: mapView)
        // Girar los dedos: el mapa los sigue
        var dAngle = Double(atan2(b.y - a.y, b.x - a.x) - atan2(last.b.y - last.a.y, last.b.x - last.a.x))
        if dAngle > .pi { dAngle -= 2 * .pi } else if dAngle < -.pi { dAngle += 2 * .pi }
        // Moverlos juntos arriba o abajo: inclinar (solo si van los dos en el mismo sentido)
        let dyA = Double(a.y - last.a.y), dyB = Double(b.y - last.b.y)
        let dPitch = dyA * dyB > 0 ? -(dyA + dyB) / 2 * Self.pitchPerPoint : 0
        // Pellizcar: acercar o alejar hacia el punto
        let before = Double(hypot(last.b.x - last.a.x, last.b.y - last.a.y)), now = Double(hypot(b.x - a.x, b.y - a.y))
        let dolly = before > 0 && now > 0 ? before / now : 1
        self.last = (a, b)
        Self.orbit(mapView.mapboxMap, around: pivot, deltaBearing: -dAngle * 180 / .pi, deltaPitch: dPitch, dolly: dolly)
    }

    private func end(in mapView: MapView) {
        ring?.removeFromSuperview()
        ring = nil
        if pivot != nil { mapView.gestures.options.panEnabled = panWasEnabled }
        pivot = nil
    }

    /// El punto del relieve bajo `point`, a la altura que se ve (con la exageración del relieve). En el
    /// cielo o sin relieve cargado, el centro del mapa.
    private static func pivot(at point: CGPoint, on map: MapboxMap) -> Pivot {
        let touched = map.coordinate(for: point)
        if touched.latitude.isFinite, touched.longitude.isFinite, let altitude = map.elevation(at: touched) {
            return Pivot(point: GeoPoint(lat: touched.latitude, lon: touched.longitude), altitude: altitude, screen: point)
        }
        let center = map.cameraState.center
        return Pivot(point: GeoPoint(lat: center.latitude, lon: center.longitude), altitude: map.elevation(at: center) ?? 0,
                     screen: map.point(for: center))
    }

    /// Gira y acerca la cámara alrededor del punto: la cámara gira entera alrededor de él (posición y
    /// orientación), así que se queda quieto en la pantalla.
    private static func orbit(_ map: MapboxMap, around pivot: Pivot, deltaBearing: Double, deltaPitch: Double, dolly: Double) {
        let state = map.cameraState
        // Dentro de los zooms del mapa
        var dolly = dolly
        let zoom = Double(state.zoom) - log2(dolly)
        if zoom > 20 { dolly = pow(2, Double(state.zoom) - 20) } else if zoom < 1 { dolly = pow(2, Double(state.zoom) - 1) }
        if deltaBearing == 0, deltaPitch == 0, dolly == 1 { return }

        if state.zoom < farZoom {
            let pitch = min(maxPitch, max(0, Double(state.pitch) + deltaPitch))
            map.setCamera(to: CameraOptions(anchor: pivot.screen, zoom: CGFloat(Double(state.zoom) - log2(dolly)),
                                            bearing: state.bearing + deltaBearing, pitch: CGFloat(pitch)))
            return
        }
        let free = map.freeCameraOptions
        guard let location = free.location, let altitude = free.altitude else { return }
        var offset = PivotOrbit.offset(camera: GeoPoint(lat: location.latitude, lon: location.longitude), cameraAltitude: altitude,
                                       pivot: pivot.point, pivotAltitude: pivot.altitude)
        // Sin pegarse al punto: como mucho, a 60 m
        let distance = (offset * offset).sum().squareRoot()
        if distance * dolly < 60 { dolly = min(1, 60 / max(distance, 1)) }
        offset *= dolly
        let next = PivotOrbit.orbit(PivotOrbit.Camera(offset: offset, bearing: state.bearing, pitch: Double(state.pitch)),
                                    deltaBearing: deltaBearing, deltaPitch: deltaPitch, maxPitch: maxPitch)
        let camera = PivotOrbit.location(offset: next.offset, pivot: pivot.point, pivotAltitude: pivot.altitude)
        free.location = CLLocationCoordinate2D(latitude: camera.point.lat, longitude: camera.point.lon)
        free.altitude = camera.altitude
        free.setPitchBearingForPitch(next.pitch, bearing: next.bearing)
        map.freeCameraOptions = free
    }

    // MARK: Aro

    /// Un aro que marca el punto alrededor del que se orbita.
    private func showRing(at point: CGPoint, in mapView: MapView) {
        ring?.removeFromSuperview()
        let ring = UIView(frame: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        ring.isUserInteractionEnabled = false
        ring.layer.cornerRadius = 9
        ring.layer.borderColor = UIColor.white.cgColor
        ring.layer.borderWidth = 2
        ring.layer.shadowColor = UIColor.black.cgColor
        ring.layer.shadowOpacity = 0.35
        ring.layer.shadowRadius = 3
        ring.layer.shadowOffset = CGSize(width: 0, height: 1)
        let dot = UIView(frame: CGRect(x: 5, y: 5, width: 8, height: 8))
        dot.layer.cornerRadius = 4
        dot.backgroundColor = UIColor(named: "AccentColor") ?? .systemOrange
        ring.addSubview(dot)
        mapView.addSubview(ring)
        self.ring = ring
    }
}
