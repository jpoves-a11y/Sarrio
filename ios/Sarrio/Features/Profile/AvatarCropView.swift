import SwiftUI
import UIKit

/// Qué se recorta: la foto de perfil (un círculo) o la portada (un rectángulo con su proporción).
enum CropShape: Equatable {
    case circle
    /// Ancho entre alto.
    case banner(aspect: CGFloat)
}

/// Recorte de una foto: la imagen a pantalla completa bajo una máscara (un círculo o la forma de la
/// portada). Se pellizca para ampliar y se arrastra para encuadrar; la máscara nunca queda con huecos.
/// «Usar» devuelve un JPEG: 512 px de lado (círculo) o 1.500 px de ancho (portada).
struct AvatarCropView: View {
    let image: UIImage
    var shape: CropShape = .circle
    var onCancel: () -> Void
    var onDone: (Data) -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let maxScale: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let frame = frameSize(in: geo.size)
            let base = baseSize(for: frame)
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .frame(width: base.width * scale, height: base.height * scale)
                    .offset(offset)
                // Velo con el hueco de la forma
                Rectangle()
                    .fill(.black.opacity(0.6))
                    .mask {
                        Rectangle()
                            .overlay(hole.frame(width: frame.width, height: frame.height).blendMode(.destinationOut))
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
                outline
                    .frame(width: frame.width, height: frame.height)
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            scale = min(maxScale, max(1, lastScale * value.magnification))
                            offset = clamp(offset, frame: frame, base: base)
                        }
                        .onEnded { _ in
                            lastScale = scale
                            lastOffset = offset
                        },
                    DragGesture()
                        .onChanged { value in
                            let proposed = CGSize(width: lastOffset.width + value.translation.width,
                                                  height: lastOffset.height + value.translation.height)
                            offset = clamp(proposed, frame: frame, base: base)
                        }
                        .onEnded { _ in lastOffset = offset }
                )
            )
            .overlay(alignment: .bottom) {
                HStack {
                    Button("Cancelar", action: onCancel)
                        .font(.sarrio(17, .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("Mueve y amplía")
                        .font(.sarrio(13))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Button("Usar") {
                        if let data = render(frame: frame, base: base) { onDone(data) }
                    }
                    .font(.sarrio(17, .bold))
                    .foregroundStyle(Theme.Colors.accent)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.l)
            }
        }
        .statusBarHidden()
        .sensoryFeedback(.impact(weight: .light), trigger: lastScale)
    }

    @ViewBuilder private var hole: some View {
        switch shape {
        case .circle: Circle()
        case .banner: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous)
        }
    }

    @ViewBuilder private var outline: some View {
        switch shape {
        case .circle: Circle().stroke(.white.opacity(0.9), lineWidth: 1)
        case .banner: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous).stroke(.white.opacity(0.9), lineWidth: 1)
        }
    }

    /// El hueco en pantalla: un círculo con margen, o la portada a todo el ancho (con margen).
    private func frameSize(in size: CGSize) -> CGSize {
        switch shape {
        case .circle:
            let side = min(size.width, size.height) - 48
            return CGSize(width: side, height: side)
        case let .banner(aspect):
            let width = size.width - 24
            return CGSize(width: width, height: width / max(aspect, 0.1))
        }
    }

    /// Tamaño de la imagen a escala 1: cubre justo el hueco.
    private func baseSize(for frame: CGSize) -> CGSize {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return frame }
        let k = max(frame.width / w, frame.height / h)
        return CGSize(width: w * k, height: h * k)
    }

    /// Que la imagen siempre cubra el hueco (sin bordes vacíos).
    private func clamp(_ o: CGSize, frame: CGSize, base: CGSize) -> CGSize {
        let maxX = max(0, (base.width * scale - frame.width) / 2)
        let maxY = max(0, (base.height * scale - frame.height) / 2)
        return CGSize(width: min(maxX, max(-maxX, o.width)), height: min(maxY, max(-maxY, o.height)))
    }

    /// Lo que queda dentro del hueco, en JPEG.
    private func render(frame: CGSize, base: CGSize) -> Data? {
        let output: CGSize = switch shape {
        case .circle: CGSize(width: 512, height: 512)
        case .banner: CGSize(width: 1_500, height: (1_500 * frame.height / frame.width).rounded())
        }
        let k = output.width / frame.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: output, format: format)
        let picture = renderer.image { _ in
            let w = base.width * scale * k, h = base.height * scale * k
            let x = (output.width - w) / 2 + offset.width * k
            let y = (output.height - h) / 2 + offset.height * k
            image.draw(in: CGRect(x: x, y: y, width: w, height: h))
        }
        return picture.jpegData(compressionQuality: shape == .circle ? 0.8 : 0.86)
    }
}
