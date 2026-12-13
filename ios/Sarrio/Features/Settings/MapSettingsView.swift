import SarrioKit
import SwiftUI

/// Ajustes → Ajustes del mapa: el mapa base de los mapas 3D (el vuelo, el vídeo y los mapas de las
/// cumbres), las curvas de nivel y senderos y los árboles 3D. Arriba, cómo queda: tu cima más alta en
/// 3D con lo elegido. Se guarda al elegir; por defecto, el satélite de siempre sin curvas.
struct MapSettingsView: View {
    @AppStorage(MapLook.key) private var look: MapLook = .satellite
    @AppStorage(MapLook.contoursKey) private var contours = false
    @AppStorage(MapLook.treesKey) private var trees3D = false
    @Environment(LibraryStore.self) private var library
    @Environment(\.peakPackStore) private var peakPackStore
    @State private var surroundings: [Peak] = []

    /// Tu cima más alta, o el Aneto si aún no hay ninguna.
    private var previewPeak: PeakRef {
        library.library?.summary.highestPeak
            ?? PeakRef(id: 0, name: "Aneto", nameEs: nil, ele: 3404, lat: 42.6311, lon: 0.6569, range: "Pirineos")
    }

    var body: some View {
        List {
            Section {
                Terrain3DView(center: previewPeak.coordinate, distance: 3_000, summits: [previewPeak],
                              orbit: true, interactive: false, surroundings: surroundings)
                    // Con otro ajuste, otro mapa (cada mapa lee el ajuste al crearse)
                    .id("\(look.rawValue)-\(contours && look.allowsContours)-\(trees3D && look.allowsTrees)")
                    .frame(height: 240)
                    .allowsHitTesting(false)
                    .listRowInsets(EdgeInsets())
                    .accessibilityLabel("Vista previa del mapa: \(previewPeak.displayName) en 3D")
            }

            Section {
                ForEach(MapLook.allCases) { option in
                    Button {
                        withAnimation(Theme.Motion.spring) { look = option }
                    } label: {
                        HStack(spacing: Theme.Spacing.m) {
                            Image(systemName: option.symbol)
                                .font(.system(size: 18, weight: .light))
                                .foregroundStyle(Theme.Colors.accent)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .font(.sarrio(16, .semibold))
                                    .foregroundStyle(Theme.Colors.textPrimary)
                                Text(option.subtitle)
                                    .font(.sarrio(13))
                                    .foregroundStyle(Theme.Colors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: Theme.Spacing.s)
                            if option == look {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.Colors.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option == look ? .isSelected : [])
                }
            } header: {
                Text("Tipo de mapa")
            } footer: {
                Text("Se aplica al vuelo 3D, al vídeo y a los mapas de las cumbres.")
            }

            Section {
                Toggle(isOn: $contours) {
                    Label("Curvas de nivel y senderos", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .disabled(!look.allowsContours)
                Toggle(isOn: $trees3D) {
                    Label("Árboles 3D (experimental)", systemImage: "tree")
                }
                .disabled(!look.allowsTrees)
            } footer: {
                Text(look == .topo
                     ? "El topográfico ya lleva sus curvas, senderos y nombres."
                     : "Curvas de nivel finas, más marcadas cada 100 m y con su cota, y los senderos y pistas. Los árboles 3D son experimentales: Mapbox no los tiene en todas partes.")
            }
        }
        .navigationTitle("Ajustes del mapa")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: look)
        .task(id: previewPeak.id) {
            let peak = GeoPoint(lat: previewPeak.lat, lon: previewPeak.lon)
            surroundings = await peakPackStore.surroundings(of: [peak], excluding: [peak])
        }
    }
}
