import CoreImage
import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI

/// รูปแบบโปร่งใสที่ซ้อนบนภาพสด ไม่ติดไปกับรูปที่ถ่าย
@MainActor
final class GhostTemplate: ObservableObject {
    @Published var original: UIImage?
    @Published var outline: UIImage?
    @Published var showsOutline = false
    @Published var opacity = 0.4
    @Published var isVisible = true
    @Published var isEditing = false
    @Published var fills = false
    @Published var mirrored = false
    @Published var scale: CGFloat = 1
    @Published var angle: Angle = .zero
    @Published var offset: CGSize = .zero
    @Published var error: String?

    var image: UIImage? { showsOutline ? (outline ?? original) : original }

    func load(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                error = "เปิดรูปนี้ไม่ได้"
                return
            }
            let result = await Task.detached(priority: .userInitiated) { Self.prepare(data) }.value
            guard let result else {
                error = "เปิดรูปนี้ไม่ได้"
                return
            }
            original = result.photo
            outline = result.lines
            reset()
            isVisible = true
        } catch {
            self.error = "โหลดรูปไม่สำเร็จ: " + error.localizedDescription
        }
    }

    func reset() {
        scale = 1
        angle = .zero
        offset = .zero
    }

    func remove() {
        original = nil
        outline = nil
        isEditing = false
        reset()
    }

    /// ย่อรูปไม่ให้กินแรม และสร้างภาพลายเส้นเตรียมไว้
    nonisolated private static func prepare(_ data: Data) -> (photo: UIImage, lines: UIImage?)? {
        guard var image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let shrink = min(1, 1800 / max(image.extent.width, image.extent.height))
        image = image.transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
        let context = CIContext()
        guard let photo = context.createCGImage(image, from: image.extent) else { return nil }

        let edges = CIFilter.edges()
        edges.inputImage = image.clampedToExtent().applyingGaussianBlur(sigma: 1.5)
        edges.intensity = 6
        let mono = CIFilter.maximumComponent()
        mono.inputImage = edges.outputImage
        // ความสว่างของขอบ → ความทึบ จะได้เส้นขาวบนพื้นใส
        let alpha = CIFilter.maskToAlpha()
        alpha.inputImage = mono.outputImage
        let lines = alpha.outputImage.flatMap { context.createCGImage($0, from: image.extent) }
        return (UIImage(cgImage: photo), lines.map { UIImage(cgImage: $0) })
    }
}

struct GhostView: View {
    @ObservedObject var ghost: GhostTemplate
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var twist: Angle = .zero

    var body: some View {
        GeometryReader { area in
            if ghost.isVisible, let image = ghost.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: ghost.fills ? .fill : .fit)
                    .scaleEffect(x: ghost.mirrored ? -1 : 1, y: 1)
                    .scaleEffect(ghost.scale * pinch)
                    .rotationEffect(ghost.angle + twist)
                    .offset(x: ghost.offset.width + drag.width, y: ghost.offset.height + drag.height)
                    .frame(width: area.size.width, height: area.size.height)
                    .opacity(ghost.opacity)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(moveGesture)
            }
        }
        .allowsHitTesting(ghost.isEditing)
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                ghost.offset.width += value.translation.width
                ghost.offset.height += value.translation.height
            }
            .simultaneously(with: MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in ghost.scale = min(max(0.2, ghost.scale * value.magnification), 8) })
            .simultaneously(with: RotateGesture()
                .updating($twist) { value, state, _ in state = value.rotation }
                .onEnded { value in ghost.angle += value.rotation })
    }
}
