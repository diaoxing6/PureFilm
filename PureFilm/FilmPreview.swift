import SwiftUI
import CoreImage
import MetalKit
import ImageIO

/// A one-frame mailbox. The capture callback never waits for a drawable or a GPU render.
final class LatestFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: CIImage?
    private var mapping: FocusTransform?

    func push(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        let image = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        lock.lock()
        frame = image
        mapping = FocusTransform(extent: image.extent, orientation: orientation)
        lock.unlock()
    }

    func sensorPoint(_ location: CGPoint, size: CGSize, aspect: PhotoAspect) -> CGPoint? {
        lock.lock()
        let current = mapping
        lock.unlock()
        return current?.sensorPoint(location, size: size, aspect: aspect)
    }

    func take() -> CIImage? {
        lock.lock()
        defer { frame = nil; lock.unlock() }
        return frame
    }
}

struct FilmPreview: UIViewRepresentable {
    let frames: LatestFrame
    let stock: FilmStock
    let aspect: PhotoAspect
    let effects: FilmEffects
    let comparing: Bool
    let onFailure: () -> Void

    func makeCoordinator() -> Renderer {
        Renderer(frames: frames, stock: stock, aspect: aspect, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: FilmEngine.shared.device)
        view.colorPixelFormat = .bgra8Unorm
        (view.layer as? CAMetalLayer)?.colorspace = FilmEngine.shared.outputColorSpace
        view.isOpaque = true
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        view.delegate = context.coordinator
        view.isPaused = false
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.stock = stock
        context.coordinator.aspect = aspect
        context.coordinator.effects = effects
        context.coordinator.comparing = comparing
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Renderer) {
        view.isPaused = true
        view.delegate = nil
    }

    final class Renderer: NSObject, MTKViewDelegate {
        let frames: LatestFrame
        var stock: FilmStock
        var aspect: PhotoAspect
        var effects = FilmEffects()
        var comparing = false
        let onFailure: () -> Void
        private let engine = FilmEngine.shared
        private let queue = FilmEngine.shared.device.makeCommandQueue()
        private let slots = DispatchSemaphore(value: 2)
        private var failed = false

        init(frames: LatestFrame, stock: FilmStock, aspect: PhotoAspect, onFailure: @escaping () -> Void) {
            self.frames = frames
            self.stock = stock
            self.aspect = aspect
            self.onFailure = onFailure
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        @MainActor
        func draw(in view: MTKView) {
            guard !failed, view.bounds.width > 0, let input = frames.take() else { return }
            guard slots.wait(timeout: .now()) == .success else { return }
            var submitted = false
            defer { if !submitted { slots.signal() } }

            let size = aspect.drawableSize(pixelWidth: view.bounds.width * view.contentScaleFactor)
            if view.drawableSize != size { view.drawableSize = size }
            guard let drawable = view.currentDrawable else { return }
            guard let buffer = queue?.makeCommandBuffer() else { fail(); return }

            let bounds = CGRect(origin: .zero, size: size)
            let framed = aspect.cropped(input, portraitPreview: true)
            guard !framed.extent.isEmpty else { return }
            let scale = size.width / framed.extent.width
            let reduced = framed.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: bounds)
            let output = comparing ? reduced : engine.render(reduced, stock: stock, effects: effects)
            let target = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: buffer)
            target.colorSpace = engine.outputColorSpace
            // A drawable's first row is the top of the display.
            target.isFlipped = true
            do {
                _ = try engine.context.startTask(toRender: output, from: bounds, to: target, at: .zero)
            } catch {
                fail()
                return
            }
            buffer.addCompletedHandler { [slots] _ in slots.signal() }
            buffer.present(drawable)
            submitted = true
            buffer.commit()
        }

        @MainActor private func fail() {
            failed = true
            DispatchQueue.main.async { self.onFailure() }
        }
    }
}
