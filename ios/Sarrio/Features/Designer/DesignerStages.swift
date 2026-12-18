import SarrioKit
import SwiftUI

// Los pasos del diseñador antes de editar: adónde ir, las rutas que llegan y la salida elegida a mano.

// MARK: - Adónde

/// «¿Adónde quieres ir?»: el buscador y las cimas más altas de lo que se ve en el mapa (también se
/// puede tocar una cima o cualquier punto del mapa).
struct DesignerDestinationStage: View {
    @Bindable var model: RouteDesignerModel
    var onSearch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("¿Adónde quieres ir?")
                .font(.sarrio(22, .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onSearch) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .regular))
                    Text("Una cima o un lugar").font(.sarrio(16))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 46)
                .background(Theme.Colors.groupedBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).stroke(Theme.Colors.separator, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Buscar una cima o un lugar")

            let peaks = highest
            if !peaks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: "En esta zona")
                    ForEach(peaks) { peak in
                        Button { model.tapPeak(peak) } label: {
                            HStack(spacing: Theme.Spacing.m) {
                                PeakBadge(count: 0, size: 34, ele: peak.ele)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(peak.nameEs ?? peak.name)
                                        .font(.sarrio(16, .semibold))
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(detail(peak))
                                        .font(.sarrio(13))
                                        .foregroundStyle(Theme.Colors.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: Theme.Spacing.s)
                                Text("Ir")
                                    .font(.sarrio(15, .semibold))
                                    .foregroundStyle(Theme.Colors.accent)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Las más altas de lo que se ve en el mapa.
    private var highest: [Peak] {
        Array(model.mapPeaks.sorted { ($0.ele ?? 0) > ($1.ele ?? 0) }.prefix(4))
    }

    private func detail(_ peak: Peak) -> String {
        [peak.ele.map { "\($0.groupedInteger) m" }, peak.range].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Rutas sugeridas

/// Las rutas que llegan al destino, una tarjeta por ruta (la elegida, resaltada; también se elige
/// tocando su línea en el mapa), «Usar esta ruta» y «Elegir yo la salida».
struct DesignerSuggestionsStage: View {
    @Bindable var model: RouteDesignerModel

    private var name: String { model.destination?.name ?? "tu destino" }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if case let .failed(message) = model.status {
                Text(message)
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Reintentar") { model.retry() }.buttonStyle(.primary)
            } else if model.findingApproaches || model.isLoading {
                HStack(spacing: Theme.Spacing.m) {
                    ProgressView()
                    Text("Buscando rutas a \(name)…")
                        .font(.sarrio(17, .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Theme.Spacing.xs)
            } else if model.approaches.isEmpty {
                Text("No hay salidas en el mapa cerca de \(name).")
                    .font(.sarrio(17, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Elegir la salida") { model.chooseStartMyself() }.buttonStyle(.primary)
            } else {
                Text(model.approaches.count == 1 ? "1 ruta a \(name)" : "\(model.approaches.count) rutas a \(name)")
                    .font(.sarrio(22, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: Theme.Spacing.s) {
                    ForEach(Array(model.approaches.enumerated()), id: \.element.id) { index, option in
                        Button {
                            withAnimation(Theme.Motion.snappy) { model.selectedApproach = index }
                        } label: {
                            ApproachCard(option: option, destination: model.destination?.point, selected: index == model.selectedApproach,
                                         highlights: highlights(for: index))
                        }
                        .buttonStyle(.pressableCard)
                        .accessibilityAddTraits(index == model.selectedApproach ? .isSelected : [])
                    }
                }
                Button("Usar esta ruta") { model.useApproach(model.selectedApproach) }
                    .buttonStyle(.primary)
                Button("Elegir yo la salida") { model.chooseStartMyself() }
                    .font(.sarrio(15, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// Lo que destaca de cada una frente a las demás.
    private func highlights(for index: Int) -> [String] {
        let all = model.approaches
        guard all.count > 1 else { return [] }
        var out: [String] = []
        let shortest = all.indices.min { all[$0].analysis.duration < all[$1].analysis.duration }
        let gentlest = all.indices.min { all[$0].analysis.gain < all[$1].analysis.gain }
        if index == shortest { out.append("La más corta") }
        if index == gentlest, gentlest != shortest { out.append("La que menos sube") }
        return out
    }
}

/// Una ruta sugerida: de dónde sale, su tiempo, sus cifras y lo que la distingue.
private struct ApproachCard: View {
    var option: ApproachOption
    var destination: GeoPoint?
    var selected: Bool
    var highlights: [String]

    var body: some View {
        let analysis = option.analysis
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(Self.title(option.approach.place))
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Spacing.s)
                Text(RouteFormat.duration(analysis.duration))
                    .font(.sarrio(17, .semibold).monospacedDigit())
                    .foregroundStyle(selected ? Theme.Colors.accent : Theme.Colors.textPrimary)
                    .minimumScaleFactor(0.7)
            }
            Text("\(RouteFormat.distance(analysis.distance)) · \(analysis.gain.groupedInteger) m de subida")
                .font(.sarrio(13).monospacedDigit())
                .foregroundStyle(Theme.Colors.textSecondary)
            ChipsFlow(spacing: 5) {
                ForEach(chips, id: \.self) { Chip(text: $0, filled: false, selected: selected) }
                ForEach(highlights, id: \.self) { Chip(text: $0, filled: true, selected: selected) }
            }
            .padding(.top, 4)
        }
        .padding(selected ? 11 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.Colors.accent.opacity(0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            .stroke(selected ? Theme.Colors.accent : Theme.Colors.separator, lineWidth: selected ? 1.5 : 0.5))
        .contentShape(Rectangle())
    }

    private var chips: [String] {
        let analysis = option.analysis
        var out = ["Ida y vuelta"]
        if let destination { out.append(Self.side(of: option.approach.place.point, from: destination)) }
        let routes = analysis.routes
        for share in analysis.markedRoutes.sorted(by: { $0.meters > $1.meters }).prefix(2) where routes.indices.contains(share.key) {
            out.append(routes[share.key].label)
        }
        if let hardest = analysis.difficulties.compactMap(\.key).max() { out.append(hardest.code) }
        if option.approach.place.isPaid { out.append("De pago") }
        if option.approach.place.isRestricted { out.append("Privado") }
        return out
    }

    /// «Desde el aparcamiento Haya Seca», «Desde el inicio de sendero», «Desde Agramonte».
    static func title(_ place: TrailPlace) -> String {
        let title = place.title
        for (prefix, article) in [("Aparcamiento", "el aparcamiento"), ("Inicio de sendero", "el inicio de sendero")] where title.hasPrefix(prefix) {
            return "Desde " + article + title.dropFirst(prefix.count)
        }
        return "Desde " + title
    }

    /// Por qué lado del destino sube: «Por el norte», «Por el sureste»…
    static func side(of start: GeoPoint, from destination: GeoPoint) -> String {
        let dy = start.lat - destination.lat
        let dx = (start.lon - destination.lon) * cos(destination.lat * .pi / 180)
        let degrees = atan2(dx, dy) * 180 / .pi
        let names = ["el norte", "el noreste", "el este", "el sureste", "el sur", "el suroeste", "el oeste", "el noroeste"]
        let index = Int((degrees + 360 + 22.5).truncatingRemainder(dividingBy: 360) / 45) % 8
        return "Por " + names[index]
    }
}

/// Una ficha pequeña: en gris (o blanca sobre la tarjeta elegida) o rellena en el color de acento.
private struct Chip: View {
    var text: String
    var filled: Bool
    var selected: Bool

    var body: some View {
        Text(text)
            .font(.sarrio(12, .semibold))
            .foregroundStyle(filled ? .white : Theme.Colors.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(filled ? Theme.Colors.accent : (selected ? Theme.Colors.surface : Theme.Colors.groupedBackground),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                .stroke(filled ? Color.clear : Theme.Colors.separator, lineWidth: 0.5))
    }
}

/// Fichas en filas: pasan a la siguiente cuando no caben (sin cortar ninguna).
private struct ChipsFlow: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: - Misma salida que llegada

/// «Misma salida que llegada»: encendido, ida y vuelta o circular; apagado, dos botones para marcar
/// en el mapa la salida y la llegada. En «Tu salida» y en las opciones del editor.
struct StartEndControls: View {
    @Bindable var model: RouteDesignerModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Toggle(isOn: Binding(get: { model.sameStartAndEnd }, set: { model.setSameStartAndEnd($0) })) {
                Text("Misma salida que llegada")
                    .font(.sarrio(15))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Theme.Colors.accent)
            .frame(minHeight: 44)
            if model.sameStartAndEnd {
                Picker("Vuelta", selection: Binding(
                    get: { model.design.ending == .otherWay ? RouteDesign.Ending.otherWay : .sameWay },
                    set: { ending in model.stage == .editing ? model.setEnding(ending) : model.setManualEnding(ending) }
                )) {
                    Text(RouteDesign.Ending.sameWay.title).tag(RouteDesign.Ending.sameWay)
                    Text(RouteDesign.Ending.otherWay.title).tag(RouteDesign.Ending.otherWay)
                }
                .pickerStyle(.segmented)
            } else {
                HStack(spacing: Theme.Spacing.s) {
                    markButton("Marcar salida", icon: "figure.hiking", step: .start,
                               value: model.hasStart ? (model.design.waypoints.first?.name ?? "Punto del mapa") : nil)
                    markButton("Marcar llegada", icon: "flag.checkered", step: .end,
                               value: model.arrival.map { $0.name ?? "Punto del mapa" })
                }
            }
        }
        .animation(Theme.Motion.spring, value: model.sameStartAndEnd)
    }

    private func markButton(_ title: String, icon: String, step: RouteDesignerModel.ManualStep, value: String?) -> some View {
        let active = model.isMarking(step)
        return Button { withAnimation(Theme.Motion.snappy) { model.mark(step) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon)
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(active ? Theme.Colors.accent : Theme.Colors.textPrimary)
                Text(active ? "Toca el mapa" : value ?? "Sin marcar")
                    .font(.sarrio(12))
                    .foregroundStyle(active ? Theme.Colors.accent : Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(active ? Theme.Colors.accent.opacity(0.08) : Theme.Colors.groupedBackground,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .stroke(active ? Theme.Colors.accent : Theme.Colors.separator, lineWidth: active ? 1.5 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - La salida a mano

/// «Tu salida»: de dónde sales (un aparcamiento o cualquier punto del mapa), cómo vuelves y, si es
/// solo ida, dónde acabas. Con las cifras de la ruta en cuanto se puede trazar.
struct DesignerManualStage: View {
    @Bindable var model: RouteDesignerModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Tu salida")
                .font(.sarrio(22, .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
            let start = model.manualStart
            if model.sameStartAndEnd {
                step(icon: start?.kind == .parking ? "p.square" : "figure.hiking", label: "Sales de",
                     value: start.map { $0.name ?? "Punto del mapa" }, placeholder: "Toca un aparcamiento (P) o el mapa",
                     active: model.stage == .manual(.start)) { model.setManualStep(.start) }
            }
            StartEndControls(model: model)
            if let analysis = model.analysis {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                    figure(RouteFormat.distance(analysis.distance), "distancia")
                    figure("\(analysis.gain.groupedInteger) m", "subida")
                    figure("\(analysis.loss.groupedInteger) m", "bajada")
                    figure(RouteFormat.duration(analysis.duration), "tiempo")
                }
                .animation(Theme.Motion.spring, value: analysis.distance)
            } else if model.computing {
                ProgressView().frame(maxWidth: .infinity)
            }
            Button("Usar esta ruta") { model.finishManual() }
                .buttonStyle(.primary)
                .disabled(!model.manualReady)
                .opacity(model.manualReady ? 1 : 0.4)
        }
    }

    private func step(icon: String, label: String, value: String?, placeholder: String, active: Bool,
                      change: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.sarrio(12, .medium)).foregroundStyle(Theme.Colors.textSecondary)
                Text(value ?? placeholder)
                    .font(.sarrio(16, .semibold))
                    .foregroundStyle(value == nil ? Theme.Colors.accent : Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            if value != nil, !active {
                Button("Cambiar", action: change)
                    .font(.sarrio(14, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, active ? 10 : 0)
        .background(active ? Theme.Colors.accent.opacity(0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(alignment: .bottom) {
            if !active { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.sarrio(20, .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.textPrimary)
                .minimumScaleFactor(0.55)
                .contentTransition(.numericText())
            Text(label).font(.statUnit).foregroundStyle(Theme.Colors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
