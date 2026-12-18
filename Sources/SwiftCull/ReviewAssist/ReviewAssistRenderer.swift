import CoreGraphics
import MetalKit
import SwiftUI

private struct ReviewAssistUniforms {
    var viewportSize: SIMD2<Float> = .zero
    var orientedSize: SIMD2<Float> = .zero
    var sourceSize: SIMD2<Float> = .zero
    var peakThreshold: Float = 0
    var orientation: UInt32 = 1
    var clipEnabled: UInt32 = 0
    var peakEnabled: UInt32 = 0
    var highlightThreshold: Float = 0
    var shadowThreshold: Float = 0
    var peakColor: SIMD4<Float> = .zero
}

private final class TextureEntry {
    let image: CGImage
    let texture: MTLTexture

    init(image: CGImage, texture: MTLTexture) {
        self.image = image
        self.texture = texture
    }
}

private struct PreparedTexture: Sendable {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let bytes: Data
}

@MainActor
final class ReviewAssistRenderer {
    static let shared: ReviewAssistRenderer? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return try? ReviewAssistRenderer(device: device)
    }()

    let device: MTLDevice
    let pixelFormat = MTLPixelFormat.bgra8Unorm
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let textures = NSCache<NSString, TextureEntry>()
    private var pending: [NSString: Task<PreparedTexture?, Never>] = [:]

    private init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else {
            throw ReviewAssistError.unavailable
        }
        self.queue = queue
        let library = try device.makeLibrary(source: ReviewAssistShaders.source, options: nil)
        guard let vertex = library.makeFunction(name: "reviewAssistVertex"),
              let fragment = library.makeFunction(name: "reviewAssistFragment") else {
            throw ReviewAssistError.unavailable
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        textures.totalCostLimit = 128 << 20
        textures.countLimit = 6
    }

    enum ReviewAssistError: Error {
        case unavailable
    }

    func cachedTexture(for image: CGImage) -> MTLTexture? {
        let key = NSString(string: String(describing: ObjectIdentifier(image)))
        return textures.object(forKey: key)?.texture
    }

    /// Releases cached textures when both overlays are switched off.
    func purge() {
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        textures.removeAllObjects()
    }

    func texture(for image: CGImage) async -> MTLTexture? {
        let key = NSString(string: String(describing: ObjectIdentifier(image)))
        if let cached = textures.object(forKey: key) { return cached.texture }
        let task: Task<PreparedTexture?, Never>
        if let existing = pending[key] {
            task = existing
        } else {
            task = BackgroundTask.launch(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                return Self.prepare(image)
            }
            pending[key] = task
        }
        let prepared = await task.value
        if pending[key] == task { pending[key] = nil }
        guard let prepared,
              let texture = makeTexture(from: prepared) else { return nil }
        let cost = texture.width * texture.height * 4
        textures.setObject(TextureEntry(image: image, texture: texture), forKey: key, cost: cost)
        return texture
    }

    private func makeTexture(from prepared: PreparedTexture) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: prepared.width,
                                                                  height: prepared.height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        prepared.bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, prepared.width, prepared.height),
                            mipmapLevel: 0, withBytes: base, bytesPerRow: prepared.bytesPerRow)
        }
        return texture
    }

    /// Normalize to raw RGBA8 sRGB bytes off the main thread. MTKTextureLoader misreads the
    /// noneSkipFirst layout returned by ImageIO thumbnails as opaque white; a shared CGContext
    /// also matches the byte scale used by the histogram.
    private nonisolated static func prepare(_ image: CGImage) -> PreparedTexture? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = ((width * 4 + 63) / 64) * 64
        var bytes = Data(count: bytesPerRow * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data: base, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                              | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return PreparedTexture(width: width, height: height, bytesPerRow: bytesPerRow, bytes: bytes)
    }

    func draw(in view: MTKView, texture: MTLTexture?, configuration: ReviewAssistConfiguration?) {
        guard view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = queue.makeCommandBuffer() else { return }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        if let texture, let configuration, configuration.isActive,
           let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            var uniforms = makeUniforms(view: view, texture: texture, configuration: configuration)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ReviewAssistUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        } else if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func makeUniforms(view: MTKView, texture: MTLTexture,
                              configuration: ReviewAssistConfiguration) -> ReviewAssistUniforms {
        let sourceWidth = Float(texture.width)
        let sourceHeight = Float(texture.height)
        let swapsDimensions: Bool
        switch configuration.orientation {
        case .leftMirrored, .right, .rightMirrored, .left: swapsDimensions = true
        default: swapsDimensions = false
        }
        let orientedWidth = swapsDimensions ? sourceHeight : sourceWidth
        let orientedHeight = swapsDimensions ? sourceWidth : sourceHeight
        let peakColor = configuration.peakColor.rgb
        var uniforms = ReviewAssistUniforms()
        uniforms.viewportSize = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        uniforms.orientedSize = SIMD2(orientedWidth, orientedHeight)
        uniforms.sourceSize = SIMD2(sourceWidth, sourceHeight)
        uniforms.peakThreshold = configuration.sensitivity.threshold
        uniforms.orientation = configuration.orientation.rawValue
        uniforms.clipEnabled = configuration.clippingWarning ? 1 : 0
        uniforms.peakEnabled = configuration.focusPeaking ? 1 : 0
        uniforms.highlightThreshold = ReviewAssistClassifier.highlightThreshold
        uniforms.shadowThreshold = ReviewAssistClassifier.shadowThreshold
        uniforms.peakColor = SIMD4(peakColor.x, peakColor.y, peakColor.z, 1)
        return uniforms
    }
}

/// Transparent, on-demand Metal view. Paused between image/settings changes so zoom, pan and quick-swipe
/// animations are handled entirely by Core Animation without re-rendering the shader.
final class ReviewAssistMetalView: MTKView {
    override var isOpaque: Bool { false }
}

private struct ReviewAssistOverlayView: NSViewRepresentable {
    let image: CGImage
    let configuration: ReviewAssistConfiguration
    let renderer: ReviewAssistRenderer

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer)
    }

    func makeNSView(context: Context) -> ReviewAssistMetalView {
        let view = ReviewAssistMetalView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = renderer.pixelFormat
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.delegate = context.coordinator
        context.coordinator.update(view: view, image: image, configuration: configuration)
        return view
    }

    func updateNSView(_ view: ReviewAssistMetalView, context: Context) {
        context.coordinator.update(view: view, image: image, configuration: configuration)
    }

    static func dismantleNSView(_ view: ReviewAssistMetalView, coordinator: Coordinator) {
        view.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private let renderer: ReviewAssistRenderer
        private var texture: MTLTexture?
        private var lastImageID: ObjectIdentifier?
        private var lastConfiguration: ReviewAssistConfiguration?

        init(renderer: ReviewAssistRenderer) {
            self.renderer = renderer
        }

        func update(view: MTKView, image: CGImage, configuration: ReviewAssistConfiguration) {
            let id = ObjectIdentifier(image)
            var changed = false
            if id != lastImageID {
                lastImageID = id
                if let ready = renderer.cachedTexture(for: image) {
                    texture = ready
                } else {
                    texture = nil
                    let renderer = self.renderer
                    Task { @MainActor [weak self, weak view] in
                        let loaded = await renderer.texture(for: image)
                        guard !Task.isCancelled else { return }
                        guard let self else { return }
                        guard self.lastImageID == id else { return }
                        self.texture = loaded
                        view?.needsDisplay = true
                    }
                }
                changed = true
            }
            if configuration != lastConfiguration {
                lastConfiguration = configuration
                changed = true
            }
            if changed { view.needsDisplay = true }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.needsDisplay = true
        }

        func draw(in view: MTKView) {
            renderer.draw(in: view, texture: texture, configuration: lastConfiguration)
        }
    }
}

private struct ReviewAssistOverlayModifier: ViewModifier {
    let image: CGImage
    let transform: PhotoTransform
    @AppStorage(ReviewAssistKeys.clippingWarning) private var clippingWarning = false
    @AppStorage(ReviewAssistKeys.focusPeaking) private var focusPeaking = false
    @AppStorage(ReviewAssistKeys.sensitivity) private var sensitivity = PeakingSensitivity.medium.rawValue
    @AppStorage(ReviewAssistKeys.peakColor) private var peakColor = PeakingColor.cyan.rawValue

    private var configuration: ReviewAssistConfiguration? {
        guard clippingWarning || focusPeaking else { return nil }
        return ReviewAssistConfiguration(
            clippingWarning: clippingWarning,
            focusPeaking: focusPeaking,
            sensitivity: PeakingSensitivity(rawValue: sensitivity) ?? .medium,
            peakColor: PeakingColor(rawValue: peakColor) ?? .cyan,
            orientation: transform.orientation
        )
    }

    func body(content: Content) -> some View {
        Group {
            if let configuration, let renderer = ReviewAssistRenderer.shared {
                content.overlay {
                    ReviewAssistOverlayView(image: image, configuration: configuration, renderer: renderer)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            } else {
                content
            }
        }
        .onChange(of: clippingWarning || focusPeaking) { _, active in
            if !active { ReviewAssistRenderer.shared?.purge() }
        }
    }
}

extension View {
    /// Applies the optional review-assist overlay in the oriented image's own coordinate space.
    /// When both warnings are off no Metal view, texture or shader pass is created.
    func reviewAssist(image: CGImage, transform: PhotoTransform) -> some View {
        modifier(ReviewAssistOverlayModifier(image: image, transform: transform))
    }
}
