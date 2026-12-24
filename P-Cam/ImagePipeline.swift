import CoreImage
import CoreImage.CIFilterBuiltins
import MetalKit
import SwiftUI

enum FrameRatio: String, CaseIterable, Identifiable {
    case fourThree = "4:3"
    case square = "1:1"
    case wide = "16:9"

    var id: String { rawValue }

    /// กว้าง ÷ สูง เมื่อถือแนวตั้ง
    var portrait: CGFloat {
        switch self {
        case .fourThree: return 3.0 / 4.0
        case .square: return 1
        case .wide: return 9.0 / 16.0
        }
    }
}

/// ชุดค่าที่ใช้แต่งภาพ ใช้ตัวเดียวกันทั้งภาพสดและรูปที่บันทึก
struct Recipe {
    var cubeSize = 0
    var cubeData: Data?
    var isRec709 = false
    var grain: Float = 0
    var vignette: Float = 0
    var ratio: FrameRatio = .fourThree

    func render(_ source: CIImage) -> CIImage {
        var image = crop(source)
        let rect = image.extent

        if let cubeData {
            let filter = CIFilter.colorCubeWithColorSpace()
            filter.inputImage = image
            filter.cubeDimension = Float(cubeSize)
            filter.cubeData = cubeData
            filter.colorSpace = CGColorSpace(name: isRec709 ? CGColorSpace.sRGB : CGColorSpace.displayP3)
            image = filter.outputImage ?? image
        }
        if vignette > 0 {
            let filter = CIFilter.vignetteEffect()
            filter.inputImage = image
            filter.center = CGPoint(x: rect.midX, y: rect.midY)
            filter.radius = Float(hypot(rect.width, rect.height) * 0.5)
            filter.intensity = vignette
            filter.falloff = 0.5
            image = filter.outputImage ?? image
        }
        if grain > 0 {
            image = addGrain(to: image, rect: rect)
        }
        return image.cropped(to: rect)
    }

    private func crop(_ image: CIImage) -> CIImage {
        let e = image.extent
        let target = e.width > e.height ? 1 / ratio.portrait : ratio.portrait
        var width = e.width
        var height = e.height
        if width / height > target { width = height * target } else { height = width / target }
        let rect = CGRect(x: e.midX - width / 2, y: e.midY - height / 2, width: width, height: height).integral
        return image.cropped(to: rect.intersection(e))
    }

    private func addGrain(to image: CIImage, rect: CGRect) -> CIImage {
        guard let noise = CIFilter.randomGenerator().outputImage else { return image }
        // ขนาดเม็ดเกรนอิงขนาดภาพ เพื่อให้ภาพสดกับรูปจริงดูใกล้กัน
        let scale = max(1, min(rect.width, rect.height) / 1100)
        let tile = CGRect(x: 0, y: 0, width: ceil(rect.width / scale) + 2, height: ceil(rect.height / scale) + 2)
        let amount = CGFloat(grain) * 0.45
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = noise.cropped(to: tile).settingAlphaOne(in: tile)
        matrix.rVector = CIVector(x: amount, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: amount, y: 0, z: 0, w: 0)
        matrix.bVector = CIVector(x: amount, y: 0, z: 0, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let bias = 0.5 - amount / 2
        matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
        guard let gray = matrix.outputImage else { return image }
        let placed = gray
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: rect.minX - scale, y: rect.minY - scale))
            .cropped(to: rect)
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = placed
        blend.backgroundImage = image
        return blend.outputImage ?? image
    }
}

/// วาดภาพสดที่ใส่ฟิลเตอร์แล้วลงจอด้วย Metal
final class PreviewRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    let device: MTLDevice?
    let context: CIContext
    private let queue: MTLCommandQueue?
    private let lock = NSLock()
    private var frame: CIImage?
    private var storedRecipe = Recipe()

    override init() {
        let gpu = MTLCreateSystemDefaultDevice()
        device = gpu
        queue = gpu?.makeCommandQueue()
        if let gpu {
            context = CIContext(mtlDevice: gpu, options: [.cacheIntermediates: false])
        } else {
            context = CIContext()
        }
        super.init()
    }

    var recipe: Recipe {
        get { lock.withLock { storedRecipe } }
        set { lock.withLock { storedRecipe = newValue } }
    }

    func push(_ buffer: CVPixelBuffer) {
        let image = CIImage(cvPixelBuffer: buffer)
        lock.withLock { frame = image }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let (current, recipe) = lock.withLock { (frame, storedRecipe) }
        guard let current,
              let drawable = view.currentDrawable,
              let commands = queue?.makeCommandBuffer() else { return }
        let size = view.drawableSize
        guard size.width > 0, size.height > 0 else { return }

        var image = recipe.render(current)
        let e = image.extent
        let scale = max(size.width / e.width, size.height / e.height)
        image = image
            .transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2))

        context.render(image, to: drawable.texture, commandBuffer: commands,
                       bounds: CGRect(origin: .zero, size: size), colorSpace: Self.colorSpace)
        commands.present(drawable)
        commands.commit()
    }
}

struct PreviewView: UIViewRepresentable {
    let renderer: PreviewRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isUserInteractionEnabled = false
        (view.layer as? CAMetalLayer)?.colorspace = PreviewRenderer.colorSpace
        view.delegate = renderer
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
