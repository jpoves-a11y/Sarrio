import Combine
import PhotosUI
import SarrioKit
import SwiftUI
import UIKit

extension Notification.Name {
    /// Has elegido otra portada (o has vuelto a la de tu techo).
    static let sarrioProfileCoverChanged = Notification.Name("sarrio.profileCoverChanged")
}

/// La portada elegida de la galería, guardada en el iPhone (una por usuario).
enum ProfileCoverStore {
    private static func url(for userId: String?) -> URL? {
        guard let userId, let folder = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                                     appropriateFor: nil, create: true) else { return nil }
        return folder.appending(path: "profile-cover-\(userId).jpg")
    }

    static func image(for userId: String?) -> UIImage? {
        url(for: userId).flatMap { UIImage(contentsOfFile: $0.path(percentEncoded: false)) }
    }

    static func hasCustom(_ userId: String?) -> Bool {
        url(for: userId).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    static func save(_ jpeg: Data, for userId: String?) {
        guard let url = url(for: userId) else { return }
        try? jpeg.write(to: url, options: .atomic)
        NotificationCenter.default.post(name: .sarrioProfileCoverChanged, object: nil)
    }

    /// Vuelve a tu techo en 3D.
    static func remove(for userId: String?) {
        guard let url = url(for: userId) else { return }
        try? FileManager.default.removeItem(at: url)
        NotificationCenter.default.post(name: .sarrioProfileCoverChanged, object: nil)
    }
}

/// Elegir una foto de la galería y encuadrarla en la forma de la portada.
struct CoverPhotoPicking: ViewModifier {
    @Binding var isPresented: Bool
    var userId: String?
    @State private var item: PhotosPickerItem?
    @State private var cropping: CropSource?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $item, matching: .images)
            .onChange(of: item) { _, picked in
                guard let picked else { return }
                Task {
                    if let data = try? await picked.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        cropping = CropSource(image: image.normalizedOrientation())
                    }
                    item = nil
                }
            }
            .fullScreenCover(item: $cropping) { source in
                AvatarCropView(image: source.image, shape: .banner(aspect: ProfileCover.aspect), onCancel: { cropping = nil }) { jpeg in
                    cropping = nil
                    ProfileCoverStore.save(jpeg, for: userId)
                }
            }
    }
}

extension View {
    func coverPhotoPicker(isPresented: Binding<Bool>, userId: String?) -> some View {
        modifier(CoverPhotoPicking(isPresented: isPresented, userId: userId))
    }
}

/// La portada del perfil. Por defecto, tu cima más alta en relieve 3D (las vistas que la app pinta
/// para el widget del vuelo), con un acercamiento muy lento, y su nombre; al tocarla, vuelas a esa
/// cima en el Globo. También puede ser una foto tuya de la galería, encuadrada a su tamaño. Se estira
/// al tirar hacia abajo. Mientras no hay vistas, una cordillera dibujada.
struct ProfileCover: View {
    static let height: CGFloat = 250
    /// La proporción para encuadrar una foto (la portada en un iPhone normal).
    static let aspect: CGFloat = 393.0 / 250.0
    /// El espacio de coordenadas del desplazamiento del perfil.
    nonisolated static let space = "profile"

    var peak: PeakRef?
    var userId: String?
    var onOpen: (Int64) -> Void

    @State private var image: UIImage?
    /// La foto elegida de la galería (en vez de tu techo).
    @State private var custom: UIImage?
    @State private var drift = false

    var body: some View {
        GeometryReader { geo in
            let pull = max(0, geo.frame(in: .named(Self.space)).minY)
            ZStack(alignment: .bottomTrailing) {
                backdrop(width: geo.size.width, height: geo.size.height + pull)
                // Para leer la hora y el engranaje arriba, y el nombre abajo
                LinearGradient(colors: [.black.opacity(0.22), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.35))
                LinearGradient(colors: [.clear, .black.opacity(0.42)], startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom)
                if custom == nil, let peak { label(peak) }
            }
            .frame(width: geo.size.width, height: geo.size.height + pull)
            .clipped()
            .offset(y: -pull)
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
        .onTapGesture {
            guard custom == nil, let id = peak?.id else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            onOpen(id)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(custom != nil ? "Portada" : peak.map { "Tu techo: \($0.displayName)" } ?? "Portada")
        .accessibilityAddTraits(peak == nil || custom != nil ? [] : .isButton)
        .task(id: peak?.id) { load() }
        .onReceive(NotificationCenter.default.publisher(for: .sarrioPeakViewsRendered)) { _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: .sarrioProfileCoverChanged)) { _ in load() }
    }

    @ViewBuilder private func backdrop(width: CGFloat, height: CGFloat) -> some View {
        if let custom {
            Image(uiImage: custom)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .transition(.opacity)
        } else if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                // Un acercamiento muy lento, como el principio de un vuelo
                .scaleEffect(drift ? 1.09 : 1, anchor: UnitPoint(x: 0.5, y: 0.34))
                .animation(.easeInOut(duration: 26).repeatForever(autoreverses: true), value: drift)
                .onAppear { drift = true }
                .transition(.opacity)
        } else {
            // Un cielo de anochecer con una cordillera clara (la hora, el engranaje y el nombre, en blanco)
            ZStack(alignment: .bottom) {
                Color(red: 0.17, green: 0.21, blue: 0.27)
                ShelfSilhouetteView(drawing: ShelfSilhouette.standard(id: "perfil-\(peak?.id ?? 0)", highest: peak?.ele), height: 120)
                    .padding(.horizontal, -8)
            }
            .frame(width: width, height: height)
        }
    }

    private func label(_ peak: PeakRef) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text("TU TECHO")
                .font(.sarrio(11, .semibold))
                .tracking(1.4)
                .opacity(0.85)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(peak.displayName).font(.sarrio(19, .semibold))
                if let ele = peak.ele {
                    Text("\(ele.groupedInteger) m").font(.sarrio(14, .medium).monospacedDigit()).opacity(0.9)
                }
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .multilineTextAlignment(.trailing)
        .padding(.trailing, Theme.Spacing.m)
        .padding(.bottom, 14)
    }

    private func load() {
        let photo = ProfileCoverStore.image(for: userId)
        let found = peak.flatMap { WidgetPublisher.view(ofPeak: $0.id) }
        withAnimation(.easeInOut(duration: 0.6)) {
            custom = photo
            image = found
        }
    }
}
