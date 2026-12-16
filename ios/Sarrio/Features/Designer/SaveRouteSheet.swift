import SarrioKit
import SwiftUI

/// Guardar la ruta diseñada: su nombre (con uno propuesto) y el tipo de salida.
struct SaveRouteSheet: View {
    @Bindable var model: RouteDesignerModel
    var onSaved: (PlannedRoute) -> Void

    @Environment(PlannedRoutesStore.self) private var routes
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sport: SportType = .hiking
    @State private var saving = false
    @FocusState private var focused: Bool

    private static let sports: [SportType] = [.hiking, .trailRunning, .mountaineering]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text(model.editing == nil ? "Guardar la ruta" : "Guardar los cambios")
                .font(.sarrio(22, .bold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.top, Theme.Spacing.l)
            VStack(alignment: .leading, spacing: 6) {
                Text("NOMBRE").font(.statLabel).tracking(1.2).foregroundStyle(Theme.Colors.textSecondary)
                TextField("Nombre de la ruta", text: $name)
                    .font(.sarrio(18, .semibold))
                    .focused($focused)
                    .submitLabel(.done)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.separator).frame(height: 0.5) }
            }
            Picker("Tipo", selection: $sport) {
                ForEach(Self.sports, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if let analysis = model.analysis {
                Text("\(RouteFormat.distance(analysis.distance)) · \(analysis.gain.groupedInteger) m de subida · \(RouteFormat.duration(analysis.duration))")
                    .font(.sarrio(14))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Text("Solo tú la ves. La tendrás en Perfil › Mis rutas y en Cumbres › Por hacer.")
                .font(.sarrio(13))
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                Task { await save() }
            } label: {
                if saving { ProgressView().tint(.white) } else { Text("Guardar") }
            }
            .buttonStyle(.primary)
            .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Colors.page)
        .onAppear {
            name = model.editing?.title ?? model.suggestedName
            sport = model.editing.map(\.sport).flatMap { Self.sports.contains($0) ? $0 : nil } ?? .hiking
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let title = name.trimmingCharacters(in: .whitespaces)
        if let saved = await model.save(name: title, sport: sport, store: routes) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onSaved(saved)
        }
    }
}

/// Buscar una cima por su nombre (en la copia de la app y, si hace falta, en el servidor).
struct DesignerPeakSearch: View {
    var select: (Peak) -> Void
    @Environment(\.peakPackStore) private var peakPackStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Peak] = []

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
