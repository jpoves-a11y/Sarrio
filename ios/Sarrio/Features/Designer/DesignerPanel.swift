import SarrioKit
import SwiftUI

/// La hoja del diseñador. Plegada: las cifras grandes (km, m+, m−, tiempo), deshacer y guardar.
/// Desplegada: avisos, sugerencias, puntos, opciones, perfil, terreno, rutas señalizadas y lo que
/// hay en el camino. Todo se recalcula al editar.
struct DesignerPanel: View {
    static let collapsed = PresentationDetent.height(196)

    @Bindable var model: RouteDesignerModel
    @Binding var detent: PresentationDetent
    var onSaved: (PlannedRoute) -> Void
    var onClose: () -> Void

    @Environment(PlannedRoutesStore.self) private var routes
    @State private var searching = false
    @State private var saving = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                switch model.stage {
                case .destination:
                    DesignerDestinationStage(model: model) { searching = true }
                case .suggestions:
                    DesignerSuggestionsStage(model: model)
                case .manual:
                    DesignerManualStage(model: model)
                case .editing:
                    editor
                }
            }
            .padding(Theme.Spacing.m)
            .padding(.top, Theme.Spacing.s)
            .animation(Theme.Motion.spring, value: model.stage)
        }
        .background(Theme.Colors.page)
        .sheet(isPresented: $searching) {
            DesignerPeakSearch { peak in
                model.tapPeak(peak)
                model.refit()
            }
        }
        .sheet(isPresented: $saving) {
            SaveRouteSheet(model: model) { saved in
                saving = false
                onSaved(saved)
            }
            .presentationDetents([.medium])
        }
        .confirmationDialog("¿Salir sin guardar la ruta?", isPresented: $model.confirmingClose, titleVisibility: .visible) {
            Button("Guardar") {
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    saving = true
                }
            }
            Button("Salir sin guardar", role: .destructive) { onClose() }
            Button("Seguir editando", role: .cancel) {}
        }
    }

    // MARK: Editar

    @ViewBuilder private var editor: some View {
        header
        if let analysis = model.analysis {
            if !analysis.warnings.isEmpty { warnings(analysis) }
            suggestions
            waypoints(analysis)
            options
            if let plan = model.plan { elevation(analysis, plan) }
            terrain(analysis)
            if !analysis.markedRoutes.isEmpty { markedRoutes(analysis) }
            if !analysis.places.isEmpty { places(analysis) }
            Button(role: .destructive) { model.clear() } label: {
                Label("Empezar de nuevo", systemImage: "trash").font(.sarrio(15, .medium))
            }
            .frame(maxWidth: .infinity)
            Text("Senderos © OpenStreetMap. Revísala antes de ir.")
                .font(.sarrio(12))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            suggestions
            if !model.design.waypoints.isEmpty { options }
        }
    }

    // MARK: Cabecera: las cifras y las acciones

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if let analysis = model.analysis {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                    figure(RouteFormat.distance(analysis.distance), "distancia")
                    figure("\(analysis.gain.groupedInteger) m", "subida")
                    figure("\(analysis.loss.groupedInteger) m", "bajada")
                    figure(RouteFormat.duration(analysis.duration), "tiempo")
                }
                .animation(Theme.Motion.spring, value: analysis.distance)
            } else {
                Text(guidance)
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.Spacing.s) {
                iconButton("arrow.uturn.backward", "Deshacer", enabled: model.canUndo) { model.undo() }
                iconButton("arrow.uturn.forward", "Rehacer", enabled: model.canRedo) { model.redo() }
                Button { searching = true } label: {
                    Label("Cima", systemImage: "magnifyingglass")
                        .font(.sarrio(14, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .stroke(Theme.Colors.textPrimary.opacity(0.18), lineWidth: 1))
                }
                .accessibilityLabel("Buscar una cima")
                Spacer(minLength: 0)
                if let count = model.analysis?.warnings.count, count > 0 {
                    Button { detent = .large } label: {
                        Label("\(count)", systemImage: "exclamationmark.triangle")
                            .font(.sarrio(14, .bold))
                            .foregroundStyle(Theme.Colors.accent)
                    }
                    .accessibilityLabel("\(count) avisos")
                }
                Button { saving = true } label: {
                    Text(model.editing == nil ? "Guardar" : "Guardar cambios")
                        .font(.sarrio(15, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .background(Theme.Colors.accent.opacity(model.analysis == nil ? 0.35 : 1),
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                }
                .disabled(model.analysis == nil)
            }
        }
    }

    private var guidance: String {
        if model.isLoading { return "Cargando los senderos…" }
        if case let .failed(message) = model.status { return message }
        if model.design.waypoints.isEmpty { return "Toca el mapa donde sales o la bandera de una cima." }
        if !model.hasStart { return "¿Desde dónde sales? Toca el mapa o elige una salida." }
        return "Ahora toca una cima o el mapa para seguir la ruta."
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.sarrio(22, .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.55)
                .contentTransition(.numericText())
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(enabled ? Theme.Colors.accent : Theme.Colors.textSecondary.opacity(0.4))
                .frame(width: 40, height: 40)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .stroke(Theme.Colors.textPrimary.opacity(0.12), lineWidth: 1))
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: Avisos

    private func warnings(_ analysis: RouteAnalysis) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(title: "Avisos")
            ForEach(analysis.warnings, id: \.self) { warning in
                Label {
                    Text(warning.title)
                        .font(.sarrio(14, .medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: warning.icon)
                        .foregroundStyle(isPrivate(warning) ? Color(uiColor: DesignerPalette.restricted) : Theme.Colors.accent)
                }
            }
        }
    }

    private func isPrivate(_ warning: RouteWarning) -> Bool {
        if case .privateWay = warning { return true }
        return false
    }

    // MARK: Sugerencias

    @ViewBuilder private var suggestions: some View {
        let items = suggestionItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                SectionHeader(title: model.hasStart ? "Sugerencias" : "Salidas")
                ForEach(items) { item in
                    HStack(alignment: .center, spacing: Theme.Spacing.m) {
                        Image(systemName: item.icon)
                            .font(.system(size: 18, weight: .light))
                            .foregroundStyle(Theme.Colors.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.sarrio(15, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.detail).font(.sarrio(13)).foregroundStyle(Theme.Colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Theme.Spacing.s)
                        Button(item.action) { item.perform() }
                            .font(.sarrio(14, .semibold))
                            .foregroundStyle(Theme.Colors.accent)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private struct Suggestion: Identifiable {
        var id: String
        var icon: String
        var title: String
        var detail: String
        var action: String
        var perform: () -> Void
    }

    private var suggestionItems: [Suggestion] {
        var items: [Suggestion] = []
        if !model.hasStart {
            for start in model.starts {
                items.append(Suggestion(
                    id: "start-\(start.id)", icon: start.place.kind == .parking ? "p.square" : "signpost.right",
                    title: start.place.title,
                    detail: startDetail(start),
                    action: "Salir de aquí", perform: { model.useStart(start) }
                ))
            }
        } else if let faster = model.fasterStart {
            items.append(Suggestion(
                id: "faster", icon: "p.square",
                title: "Salir de \(faster.start.place.title)",
                detail: "Llegarías a la cima \(RouteFormat.duration(faster.saving)) antes. \(startDetail(faster.start))",
                action: "Cambiar", perform: { model.useStart(faster.start) }
            ))
        }
        for alternative in model.result?.alternatives ?? [] {
            switch alternative {
            case let .otherWayBack(extra):
                items.append(Suggestion(
                    id: "loop", icon: "arrow.triangle.capsulepath",
                    title: "Volver por otro camino",
                    detail: extra >= 0 ? "Ruta circular, \(RouteFormat.distance(extra)) más." : "Ruta circular, \(RouteFormat.distance(-extra)) menos.",
                    action: "Usar", perform: { model.useAlternative(alternative) }
                ))
            case let .avoidPrivate(extra):
                items.append(Suggestion(
                    id: "private", icon: "hand.raised",
                    title: "Sin pasar por caminos privados",
                    detail: "Hay alternativa: \(RouteFormat.distance(max(0, extra))) más.",
                    action: "Usar", perform: { model.useAlternative(alternative) }
                ))
            }
        }
        for nearby in model.result?.nearbyPeaks ?? [] {
            let name = nearby.peak.nameEs ?? nearby.peak.name
            let ele = nearby.peak.ele.map { " (\($0.groupedInteger) m)" } ?? ""
            items.append(Suggestion(
                id: "peak-\(nearby.peak.id)", icon: "mountain.2",
                title: "\(name)\(ele)",
                detail: "Queda a \(RouteFormat.distance(nearby.distance)) de tu ruta.",
                action: "Añadir", perform: { model.useNearbyPeak(nearby) }
            ))
        }
        // Rutas señalizadas cerca que la ruta aún no pisa
        let routes = model.analysis?.routes ?? []
        let used = Set((model.analysis?.markedRoutes ?? []).compactMap { routes.indices.contains($0.key) ? routes[$0.key].id : nil })
        for marked in model.markedRoutes.prefix(3) where !used.contains(marked.route.id) {
            var detail = "Ruta señalizada de \(RouteFormat.distance(marked.length))"
            if let name = marked.route.name, name != marked.route.label { detail = name + " · " + detail }
            items.append(Suggestion(
                id: "route-\(marked.route.id)", icon: "signpost.right.and.left",
                title: marked.route.label, detail: detail,
                action: "Seguirla", perform: { model.follow(marked) }
            ))
        }
        return items
    }

    private func startDetail(_ start: RouteSuggestions.Start) -> String {
        var parts = ["\(RouteFormat.duration(start.duration)) y \(start.gain.groupedInteger) m de subida hasta la cima"]
        if start.place.isPaid { parts.append("de pago") }
        if start.place.isRestricted { parts.append("privado o solo clientes") }
        return parts.joined(separator: " · ")
    }

    // MARK: Puntos

    private func waypoints(_ analysis: RouteAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Puntos")
            ForEach(Array(model.design.waypoints.enumerated()), id: \.element.id) { index, waypoint in
                HStack(spacing: Theme.Spacing.m) {
                    Text(index == 0 ? "S" : "\(index)")
                        .font(.sarrio(13, .bold).monospacedDigit())
                        .foregroundStyle(waypoint.kind == .summit ? .white : Theme.Colors.accent)
                        .frame(width: 26, height: 26)
                        .background(waypoint.kind == .summit ? Theme.Colors.accent : Theme.Colors.groupedBackground,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(of: waypoint, at: index))
                            .font(.sarrio(15, .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(legDetail(index, waypoint, analysis))
                            .font(.sarrio(12))
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        if index > 0 {
                            Button { model.toggleMode(waypoint.id) } label: {
                                Label(waypoint.mode == .trails ? "Llegar en línea recta" : "Llegar por senderos",
                                      systemImage: waypoint.mode == .trails ? "line.diagonal" : "point.topleft.down.to.point.bottomright.curvepath")
                            }
                        }
                        if index > 1 {
                            Button { model.reorder(from: IndexSet(integer: index), to: index - 1) } label: { Label("Antes", systemImage: "arrow.up") }
                        }
                        if index > 0, index < model.design.waypoints.count - 1 {
                            Button { model.reorder(from: IndexSet(integer: index), to: index + 2) } label: { Label("Después", systemImage: "arrow.down") }
                        }
                        Button(role: .destructive) { model.remove(waypoint.id) } label: { Label("Quitar", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Opciones de \(name(of: waypoint, at: index))")
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func name(of waypoint: RouteDesign.Waypoint, at index: Int) -> String {
        if let name = waypoint.name { return name }
        return index == 0 ? "Salida" : "Paso \(index)"
    }

    private func legDetail(_ index: Int, _ waypoint: RouteDesign.Waypoint, _ analysis: RouteAnalysis) -> String {
        guard index > 0, index < analysis.waypointTimes.count else {
            return waypoint.kind == .parking ? "Aparcamiento" : "Salida"
        }
        var text = "\(RouteFormat.distance(analysis.waypointDistances[index])) · \(RouteFormat.duration(analysis.waypointTimes[index]))"
        if waypoint.mode == .straight { text += " · en línea recta" }
        return text
    }

    // MARK: Opciones

    private var options: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeader(title: "Opciones")
            Picker("Vuelta", selection: Binding(get: { model.design.ending }, set: { model.setEnding($0) })) {
                ForEach(RouteDesign.Ending.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            // En su propia fila: el menú con el nombre largo se montaba sobre los interruptores
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Dificultad máxima").font(.sarrio(15)).foregroundStyle(Theme.Colors.textPrimary)
                Picker("Dificultad máxima", selection: Binding(
                    get: { model.design.profile.maxDifficulty },
                    set: { value in model.setProfile { $0.maxDifficulty = value } }
                )) {
                    ForEach(TrailDifficulty.allCases, id: \.self) { d in Text(d.code).tag(d) }
                }
                .pickerStyle(.segmented)
                Text(model.design.profile.maxDifficulty.title)
                    .font(.sarrio(13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                toggle("Evitar carreteras", \.avoidRoads)
                toggle("Preferir rutas señalizadas (GR, PR, SL)", \.preferMarked)
                toggle("Evitar caminos privados", \.avoidPrivate)
            }
        }
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<RouteProfile, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.design.profile[keyPath: key] }, set: { value in model.setProfile { $0[keyPath: key] = value } })) {
            Text(title)
                .font(.sarrio(15))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(Theme.Colors.accent)
        .frame(minHeight: 48)
    }

    // MARK: Perfil de elevación

    private func elevation(_ analysis: RouteAnalysis, _ plan: ReplayPlan) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(title: "Elevación")
            ScrubbableProfile(plan: plan, fraction: $model.profileFraction)
            HStack(spacing: Theme.Spacing.l) {
                if let min = analysis.minElevation { small("\(min.groupedInteger) m", "mínima") }
                if let max = analysis.maxElevation { small("\(max.groupedInteger) m", "máxima") }
                if let steepest = analysis.steepest { small("\(Int(abs(steepest.grade).rounded())) %", "lo más empinado") }
            }
        }
    }

    private func small(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.sarrio(17, .bold).monospacedDigit()).foregroundStyle(Theme.Colors.textPrimary)
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    // MARK: Terreno

    private func terrain(_ analysis: RouteAnalysis) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeader(title: "Terreno")
            BreakdownBar(title: "Tipo de camino", total: analysis.distance, items: analysis.kinds.map { share in
                BreakdownBar.Item(label: share.key.title, meters: share.meters, color: share.key.color)
            })
            BreakdownBar(title: "Superficie", total: analysis.surfaces.reduce(0) { $0 + $1.meters }, items: analysis.surfaces.map { share in
                BreakdownBar.Item(label: share.key.title, meters: share.meters, color: share.key.color)
            })
            BreakdownBar(title: "Dificultad", total: analysis.difficulties.reduce(0) { $0 + $1.meters }, items: analysis.difficulties.map { share in
                BreakdownBar.Item(label: share.key.label, meters: share.meters, color: share.key.color)
            })
            BreakdownBar(title: "Pendiente", total: analysis.slopes.total, items: slopeItems(analysis.slopes))
            if analysis.privateMeters > 0 {
                Label("\(RouteFormat.distance(analysis.privateMeters)) por caminos privados", systemImage: "hand.raised")
                    .font(.sarrio(14, .medium))
                    .foregroundStyle(Color(uiColor: DesignerPalette.restricted))
            }
        }
    }

    private func slopeItems(_ slopes: ActivityAnalysis.SlopeBuckets) -> [BreakdownBar.Item] {
        let items: [BreakdownBar.Item] = [
            BreakdownBar.Item(label: "Menos del 5 %", meters: slopes.flat, color: SlopeClass.flat.color),
            BreakdownBar.Item(label: "5-10 %", meters: slopes.easy, color: SlopeClass.easy.color),
            BreakdownBar.Item(label: "10-20 %", meters: slopes.moderate, color: SlopeClass.moderate.color),
            BreakdownBar.Item(label: "20-30 %", meters: slopes.hard, color: SlopeClass.hard.color),
            BreakdownBar.Item(label: "Más del 30 %", meters: slopes.veryHard, color: SlopeClass.veryHard.color),
        ]
        return items.filter { $0.meters > 0 }
    }

    // MARK: Rutas señalizadas y sitios

    private func markedRoutes(_ analysis: RouteAnalysis) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(title: "Rutas señalizadas")
            ForEach(analysis.markedRoutes, id: \.key) { share in
                if analysis.routes.indices.contains(share.key) {
                    let route = analysis.routes[share.key]
                    HStack {
                        Image(systemName: "signpost.right.and.left").foregroundStyle(Theme.Colors.accent)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(route.label).font(.sarrio(15, .semibold)).foregroundStyle(Theme.Colors.textPrimary)
                            if let name = route.name, name != route.label {
                                Text(name).font(.sarrio(12)).foregroundStyle(Theme.Colors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Text(RouteFormat.distance(share.meters)).font(.sarrio(14, .bold).monospacedDigit())
                    }
                }
            }
        }
    }

    private func places(_ analysis: RouteAnalysis) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionHeader(title: "En el camino")
            ForEach(analysis.places) { item in
                HStack {
                    Image(systemName: icon(for: item.place.kind)).foregroundStyle(Theme.Colors.accent).frame(width: 24)
                    Text(item.place.name.map { "\($0) · \(item.place.kind.title.lowercased())" } ?? item.place.kind.title)
                        .font(.sarrio(14))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text("km \(String(format: "%.1f", item.along / 1_000).replacingOccurrences(of: ".", with: ","))")
                        .font(.sarrio(13, .semibold).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
        }
    }

    private func icon(for kind: TrailPlace.Kind) -> String {
        switch kind {
        case .parking: "p.square"
        case .trailhead: "signpost.right"
        case .water: "drop"
        case .hut, .wildernessHut, .shelter: "house"
        case .viewpoint: "binoculars"
        }
    }
}

/// Una barra repartida por colores con su leyenda (tipo de camino, superficie, dificultad, pendiente).
struct BreakdownBar: View {
    struct Item: Identifiable {
        var label: String
        var meters: Double
        var color: Color
        var id: String { label }
    }

    var title: String
    var total: Double
    var items: [Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.sarrio(13, .semibold)).foregroundStyle(Theme.Colors.textSecondary)
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(items) { item in
                        Rectangle()
                            .fill(item.color)
                            .frame(width: max(2, geo.size.width * share(item)))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            // Leyenda: lo que pesa, en orden
            FlowLegend(items: items.filter { share($0) >= 0.01 }, total: total)
        }
        .accessibilityElement(children: .combine)
    }

    private func share(_ item: Item) -> Double { total > 0 ? item.meters / total : 0 }
}

private struct FlowLegend: View {
    var items: [BreakdownBar.Item]
    var total: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 10, height: 10)
                    Text(item.label).font(.sarrio(13)).foregroundStyle(Theme.Colors.textPrimary)
                    Spacer()
                    Text(RouteFormat.distance(item.meters)).font(.sarrio(13, .medium).monospacedDigit()).foregroundStyle(Theme.Colors.textSecondary)
                    Text("\(Int((total > 0 ? item.meters / total * 100 : 0).rounded())) %")
                        .font(.sarrio(13, .bold).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }
}
