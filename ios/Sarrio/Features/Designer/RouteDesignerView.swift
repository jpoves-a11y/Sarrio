import CoreLocation
import SarrioKit
import SwiftUI

/// El diseñador de rutas a pantalla completa: el mapa con la red de senderos y, encima, una hoja
/// con las cifras, los avisos, las sugerencias, los puntos, las opciones y el análisis.
struct RouteDesignerView: View {
    let request: PlannedRoutesStore.PlannerRequest

    @Environment(PlannedRoutesStore.self) private var routes
    @Environment(LibraryStore.self) private var library
    @Environment(DeepLinks.self) private var deepLinks
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(\.dismiss) private var dismiss
    @State private var model: RouteDesignerModel?
    @State private var showsPanel = false
    @State private var detent: PresentationDetent = DesignerPanel.collapsed

    /// Donde abre el mapa: la ruta que se edita, la cima pedida, tu última cumbre o el Pirineo.
    private var initialCenter: CLLocationCoordinate2D {
        if let box = request.route?.bbox { return box.center }
        if let peak = request.peak { return peak.coordinate }
        if let last = library.peakGroups.first?.peak { return last.coordinate }
        return CLLocationCoordinate2D(latitude: 42.63, longitude: 0.4)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let model {
                DesignerMapView(
                    center: model.center,
                    overlay: model.overlay,
                    overlayVersion: model.overlayVersion,
                    showTrails: model.showTrails,
                    peaks: model.mapPeaks,
                    waypoints: model.design.waypoints,
                    route: model.route,
                    track: model.analysis?.track ?? [],
                    trackSegments: model.analysis?.trackSegments ?? [],
                    colorMode: model.colorMode,
                    resultVersion: model.resultVersion,
                    scrubPoint: model.scrubPoint,
                    fitToken: model.fitToken,
                    onTapMap: { model.tapMap($0) },
                    onTapRoute: { model.tapRoute($0) },
                    onTapPeak: { model.tapPeak($0) },
                    onTapPlace: { model.selectedPlace = $0 },
                    onMoveWaypoint: { model.move($0, to: $1) },
                    onIdle: { center, zoom in
                        Task { await model.cameraIdle(at: GeoPoint(lat: center.latitude, lon: center.longitude), zoom: zoom) }
                    }
                )
                .ignoresSafeArea()

                VStack(spacing: Theme.Spacing.s) {
                    topBar(model)
                    if let place = model.selectedPlace { placeCard(place, model) }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .animation(Theme.Motion.spring, value: model.selectedPlace?.id)
            }
        }
        .task {
            guard model == nil else { return }
            let created = RouteDesignerModel(peakPackStore: peakPackStore, center: initialCenter, peak: request.peak, editing: request.route)
            model = created
            // La hoja, ya con la pantalla a la vista
            try? await Task.sleep(for: .milliseconds(350))
            showsPanel = true
            await created.start()
        }
        .sheet(isPresented: $showsPanel) {
            if let model {
                DesignerPanel(model: model, detent: $detent, onSaved: saved, onClose: close)
                    .presentationDetents([DesignerPanel.collapsed, .medium, .large], selection: $detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(Theme.Radius.hero)
                    .interactiveDismissDisabled()
            }
        }
    }

    // MARK: Arriba

    private func topBar(_ model: RouteDesignerModel) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Button { requestClose(model) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel("Cerrar")

            statusChip(model)
            Spacer(minLength: 0)

            Button { model.refit() } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 40, height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel("Encuadrar la ruta")

            Menu {
                Picker("Colorear la ruta por", selection: Binding(get: { model.colorMode }, set: { model.colorMode = $0 })) {
                    ForEach(RouteDesignerModel.ColorMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Senderos de la zona", isOn: Binding(get: { model.showTrails }, set: { model.showTrails = $0 }))
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 40, height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel("Capas del mapa")
        }
    }

    @ViewBuilder private func statusChip(_ model: RouteDesignerModel) -> some View {
        switch model.status {
        case let .loading(text):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(text).font(.sarrio(13, .medium)).foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .elevation(.medium)
        case .failed:
            Button { model.retry() } label: {
                Label("Reintentar", systemImage: "arrow.clockwise")
                    .font(.sarrio(13, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
        case .idle:
            if model.computing { ProgressView().controlSize(.small).padding(8) }
        }
    }

    /// Un sitio tocado en el mapa: qué es y usarlo en la ruta.
    private func placeCard(_ place: TrailPlace, _ model: RouteDesignerModel) -> some View {
        Card(elevation: .high) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.title).font(.sarrio(16, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(placeDetail(place)).font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Spacing.s)
                Button { model.selectedPlace = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.Colors.textSecondary)
                }
                .accessibilityLabel("Cerrar")
            }
            Button(place.kind.isStart ? "Salir de aquí" : "Pasar por aquí") { model.usePlace(place) }
                .buttonStyle(.primary)
        }
    }

    private func placeDetail(_ place: TrailPlace) -> String {
        var parts = [place.kind.title]
        if place.kind == .parking {
            if place.isPaid { parts.append("de pago") }
            if place.isRestricted { parts.append("privado o solo clientes") }
            if let capacity = place.capacity { parts.append("\(capacity) plazas") }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Cerrar y guardar

    /// Con cambios sin guardar, pregunta antes (desde la hoja, que es lo que está delante).
    private func requestClose(_ model: RouteDesignerModel) {
        if model.hasUnsavedChanges, showsPanel {
            model.confirmingClose = true
        } else {
            close()
        }
    }

    private func close() {
        showsPanel = false
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            dismiss()
        }
    }

    private func saved(_ route: PlannedRoute) {
        // Una nueva se abre en Cumbres › Por hacer; una editada vuelve a su ficha
        if request.route == nil { deepLinks.tab = .summits }
        close()
    }
}
