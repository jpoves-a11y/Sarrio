import CoreLocation
import SarrioKit
import SwiftUI

/// Planificar una ruta: tocas en el mapa desde dónde sales y las cimas a las que quieres subir, y
/// Sarrio la traza por los senderos de OpenStreetMap. Se guarda en «Por hacer», con todo lo demás
/// (sin conexión, navegación, vuelo 3D).
struct RoutePlannerView: View {
    let request: PlannedRoutesStore.PlannerRequest

    @Environment(PlannedRoutesStore.self) private var routes
    @Environment(LibraryStore.self) private var library
    @Environment(DeepLinks.self) private var deepLinks
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(\.dismiss) private var dismiss
    @State private var model: RoutePlannerModel?
    @State private var fitToken = 0
    @State private var focus: CLLocationCoordinate2D?
    @State private var searching = false
    @State private var saving = false

    /// Donde abre el mapa: la cima pedida, tu última cumbre o el Pirineo.
    private var initialCenter: CLLocationCoordinate2D {
        if let peak = request.peak { return peak.coordinate }
        if let last = library.peakGroups.first?.peak { return last.coordinate }
        return CLLocationCoordinate2D(latitude: 42.63, longitude: 0.4)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let model {
                PlannerMapView(
                    initialCenter: initialCenter,
                    peaks: model.nearbyPeaks,
                    selected: model.targets.map(\.id),
                    start: model.start,
                    route: model.result?.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? [],
                    fitToken: fitToken,
                    focus: focus,
                    onTapMap: { model.start = $0 },
                    onTapPeak: { model.toggle(PeakRef($0)) },
                    onIdle: { center in Task { await model.loadPeaks(around: center) } }
                )
                .ignoresSafeArea()

                VStack {
                    topBar
                    Spacer()
                }
                .padding(.horizontal, Theme.Spacing.m)

                panel(model)
                    .padding(.horizontal, Theme.Spacing.s)
                    .padding(.bottom, Theme.Spacing.s)
            }
        }
        .task {
            guard model == nil else { return }
            let created = RoutePlannerModel(peakPackStore: peakPackStore, peak: request.peak)
            model = created
            await created.loadPeaks(around: initialCenter)
        }
        .sheet(isPresented: $searching) {
            PeakSearchSheet { peak in
                model?.toggle(PeakRef(peak))
                focus = CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon)
                fitToken += 1
                Task { await model?.loadPeaks(around: CLLocationCoordinate2D(latitude: peak.lat, longitude: peak.lon)) }
            }
            .presentationDetents([.large])
        }
    }

    // MARK: Arriba

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
            .accessibilityLabel("Cerrar")
            Spacer()
            Button { searching = true } label: {
                Label("Buscar una cima", systemImage: "magnifyingglass")
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .elevation(.medium)
            }
        }
    }

    // MARK: Tarjeta

    private func panel(_ model: RoutePlannerModel) -> some View {
        @Bindable var model = model
        return Card(elevation: .high) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    if model.phase == .planned, let result = model.result {
                        resultView(model, result)
                    } else {
                        steps(model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 380)
        }
        .animation(Theme.Motion.spring, value: model.phase)
    }

    @ViewBuilder private func steps(_ model: RoutePlannerModel) -> some View {
        @Bindable var model = model
        // 1. Salida
        VStack(alignment: .leading, spacing: 6) {
            stepTitle(1, "Salida", done: model.start != nil)
            HStack {
                Text(model.start == nil ? "Toca el mapa donde quieres salir." : "Elegida. Toca el mapa para cambiarla.")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Spacing.s)
                Button {
                    Task {
                        await model.useMyLocation()
                        if let start = model.start { focus = start; fitToken += 1 }
                    }
                } label: {
                    if model.locating { ProgressView().controlSize(.small) } else { Label("Mi ubicación", systemImage: "location") }
                }
                .font(.sarrio(13, .semibold))
                .foregroundStyle(Theme.Colors.accent)
                .disabled(model.locating)
            }
        }

        // 2. Cimas
        VStack(alignment: .leading, spacing: 6) {
            stepTitle(2, "Cimas", done: !model.targets.isEmpty)
            if model.targets.isEmpty {
                Text("Toca la bandera de una cima en el mapa o búscala. Puedes elegir varias, en orden.")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(model.targets.enumerated()), id: \.element.id) { index, peak in
                            Button { model.remove(peak) } label: {
                                HStack(spacing: 4) {
                                    Text("\(index + 1)").font(.sarrio(12, .bold).monospacedDigit())
                                    Text(peak.displayName).font(.sarrio(13, .semibold))
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Theme.Colors.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                            }
                            .accessibilityLabel("Quitar \(peak.displayName)")
                        }
                    }
                }
            }
        }

        // Opciones
        VStack(spacing: 2) {
            Toggle(isOn: $model.returnToStart) { optionText("Volver a la salida") }
            if model.returnToStart {
                Toggle(isOn: $model.differentReturn) { optionText("Por otro camino si lo hay") }
            }
            Toggle(isOn: $model.allowClimbing) { optionText("Permitir alpinismo exigente (T5-T6)") }
        }
        .tint(Theme.Colors.accent)

        switch model.phase {
        case let .working(text):
            HStack(spacing: Theme.Spacing.s) {
                ProgressView().controlSize(.small)
                Text(text).font(.sarrio(14, .medium)).foregroundStyle(Theme.Colors.textSecondary)
            }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.sarrio(14, .medium))
                    .foregroundStyle(Theme.Colors.accent)
                    .fixedSize(horizontal: false, vertical: true)
                if model.suggestedParking != nil {
                    Button("Salir del aparcamiento más cercano") {
                        model.useSuggestedParking()
                        Task { await plan(model) }
                    }
                    .font(.sarrio(14, .semibold))
                }
            }
        default:
            EmptyView()
        }

        Button { Task { await plan(model) } } label: { Label("Trazar ruta", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            .buttonStyle(.primary)
            .disabled(!model.canPlan)
    }

    @ViewBuilder private func resultView(_ model: RoutePlannerModel, _ result: RoutePlannerModel.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.title)
                .font(.sarrio(20, .bold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.returnToStart ? "Ida y vuelta desde la salida" : "Solo ida")
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
        }
        StatRow(stats: [
            ("Distancia", (result.estimate.distance / 1000).formatted(.number.precision(.fractionLength(1))), "km"),
            ("Desnivel", result.estimate.elevationGain.groupedInteger, "m"),
            ("Tiempo", result.estimate.duration.hoursAndMinutes, nil),
        ])
        if let hardest = result.hardest, hardest >= .t3 {
            Label("Tiene tramos \(hardest.code): \(hardest.title.lowercased()).", systemImage: "exclamationmark.triangle")
                .font(.sarrio(14, .semibold))
                .foregroundStyle(Theme.Colors.accent)
                .fixedSize(horizontal: false, vertical: true)
        }
        if result.offTrail > 50 {
            Label("\(Int((result.offTrail / 10).rounded()) * 10) m campo a través, sin sendero.", systemImage: "figure.hiking")
                .font(.sarrio(14, .medium))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("Trazada con los senderos de OpenStreetMap. Revísala antes de ir: puede haber caminos cerrados, perdidos o mal dibujados.")
            .font(.sarrio(12))
            .foregroundStyle(Theme.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        Button {
            Task { await save(model, result) }
        } label: {
            if saving { ProgressView().tint(.white) } else { Label("Guardar en Por hacer", systemImage: "map") }
        }
        .buttonStyle(.primary)
        .disabled(saving)
        Button("Cambiar la salida o las cimas") { model.reopen() }
            .font(.sarrio(14, .semibold))
            .foregroundStyle(Theme.Colors.accent)
            .frame(maxWidth: .infinity)
    }

    private func stepTitle(_ number: Int, _ title: String, done: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle" : "\(number).circle")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Theme.Colors.accent)
            Text(title.uppercased())
                .font(.sarrio(12, .semibold)).tracking(1.2)
                .foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    private func optionText(_ text: String) -> some View {
        Text(text).font(.sarrio(15)).foregroundStyle(Theme.Colors.textPrimary)
    }

    // MARK: Acciones

    private func plan(_ model: RoutePlannerModel) async {
        await model.plan()
        if model.phase == .planned { fitToken += 1 }
    }

    private func save(_ model: RoutePlannerModel, _ result: RoutePlannerModel.Result) async {
        saving = true
        defer { saving = false }
        guard await routes.savePlanned(points: result.points, title: model.title, peaks: model.targets) != nil else { return }
        // La ficha de la ruta se abre en Cumbres › Por hacer
        deepLinks.tab = .summits
        dismiss()
    }
}

/// Buscar una cima por su nombre (en la copia de la app y, si hace falta, en el servidor).
private struct PeakSearchSheet: View {
    var select: (Peak) -> Void
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Peak] = []
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List(results) { peak in
                Button {
                    select(peak)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peak.nameEs ?? peak.name).font(.sarrio(16, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                            if let range = peak.range {
                                Text(range).font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
                            }
                        }
                        Spacer()
                        if let ele = peak.ele {
                            Text("\(ele.groupedInteger) m").font(.sarrio(15, .bold).monospacedDigit()).foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Aneto, Moncayo, Mulhacén…")
            .navigationTitle("Buscar una cima")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            }
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard q.count >= 2 else { results = []; return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                results = await peakPackStore.search(q, limit: 30)
            }
        }
    }
}
