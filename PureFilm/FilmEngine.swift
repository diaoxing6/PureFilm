import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Metal

/// Filters are local to each render. Only immutable images, color data, a thread-safe
/// date plate cache and CIContext are shared between preview, capture and import.
final class FilmEngine: @unchecked Sendable {
    static let shared = FilmEngine()

    let device: MTLDevice
    let context: CIContext
    let outputColorSpace: CGColorSpace
    private let textures: [GrainLevel: CIImage]
    private let dateBack = DateBack()

    private init() {
        guard let gpu = MTLCreateSystemDefaultDevice(),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            preconditionFailure("Pure Film 需要支持 Metal 和 sRGB 的设备。")
        }
        device = gpu
        outputColorSpace = space
        // Explicit display-referred sRGB matches the LUTs and the highlight threshold.
        var options: [CIContextOption: Any] = [
            .workingColorSpace: space,
            .outputColorSpace: space,
            .cacheIntermediates: false
        ]
        if #available(iOS 17, macOS 14, *) {
            // Let Core Image tile large exports instead of keeping full-size intermediates.
            options[.memoryTarget] = 256
        }
        context = CIContext(mtlDevice: gpu, options: options)
        var noise = [GrainLevel: CIImage]()
        for level in GrainLevel.allCases where level != .off {
            noise[level] = Self.makeGrain(amplitude: level.amplitude)
        }
        textures = noise
    }

    /// Input is already upright. Keep its extent and let the caller handle display scaling.
    func render(_ image: CIImage, stock: FilmStock, effects: FilmEffects = FilmEffects(),
                date: Date = Date()) -> CIImage {
        // An unavailable profile must never substitute a different look in the preview.
        renderIfAvailable(image, stock: stock, effects: effects, date: date) ?? image
    }

    private func renderIfAvailable(_ image: CIImage, stock: FilmStock, effects: FilmEffects,
                                   date: Date) -> CIImage? {
        let bounds = image.extent
        guard !bounds.isEmpty, !bounds.isInfinite,
              let table = FilmLibrary.shared.tables[stock],
              let curve = FilmLibrary.shared.inputCurve else { return nil }

        // Intensity affects only the color transform. The zero end must bypass both
        // the contrast compensation and the cube. Grain, mist and date stay independent.
        let strength = min(1, max(0, effects.intensity))
        var graded = image
        if strength > 0 {
            let input = CIFilter.colorCurves()
            input.inputImage = image
            input.curvesData = curve
            input.curvesDomain = CIVector(x: 0, y: 1)
            input.colorSpace = outputColorSpace
            guard let compensated = input.outputImage else { return nil }
            let cube = CIFilter.colorCube()
            cube.inputImage = compensated
            cube.cubeDimension = Float(FilmLibrary.dimension)
            cube.cubeData = table
            guard let full = cube.outputImage else { return nil }
            if strength < 1 {
                let mix = CIFilter.mix()
                mix.inputImage = full
                mix.backgroundImage = image
                mix.amount = Float(strength)
                guard let mixed = mix.outputImage else { return nil }
                graded = mixed
            } else {
                graded = full
            }
        }

        let shortSide = min(bounds.width, bounds.height)
        var result = Self.addBloom(to: graded, shortSide: shortSide, mist: min(1, max(0, effects.mist)))
        if let grain = textures[effects.grain] {
            let size = effects.grain.scale(shortSide: shortSide)
            let texture = grain.transformed(by: CGAffineTransform(scaleX: size, y: size))
                .cropped(to: bounds)
            let blend = CIFilter.softLightBlendMode()
            blend.inputImage = texture
            blend.backgroundImage = result
            result = blend.outputImage ?? result
        }
        let vignette = CIFilter.vignette()
        vignette.inputImage = result
        vignette.intensity = 0.22
        vignette.radius = 1.2
        result = (vignette.outputImage ?? result).cropped(to: bounds)
        return effects.dateStamp ? dateBack.overlay(on: result, date: date) : result
    }

    /// ImageIO decodes a bounded, already upright preview, not a full 48 MP bitmap.
    /// Before and after share the crop. Only the untouched view omits the date and optics.
    func previewForImport(_ data: Data, stock: FilmStock, aspect: PhotoAspect?, effects: FilmEffects,
                          date: Date, original: Bool) throws -> CGImage {
        try autoreleasepool {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1536,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { throw FilmError.decode }

            let upright = CIImage(cgImage: thumb, options: [.toneMapHDRtoSDR: true])
            let framed = aspect?.cropped(upright) ?? upright
            guard !framed.extent.isEmpty else { throw FilmError.decode }
            let output: CIImage
            if original {
                output = framed
            } else {
                guard let rendered = renderIfAvailable(framed, stock: stock, effects: effects, date: date)
                else { throw FilmError.profileUnavailable }
                output = rendered
            }
            guard let preview = context.createCGImage(output, from: output.extent, format: .RGBA8,
                                                      colorSpace: outputColorSpace) else { throw FilmError.preview }
            return preview
        }
    }

    /// Use full image bytes, never a preview buffer. A nil import aspect preserves the photo.
    func develop(_ data: Data, stock: FilmStock, aspect: PhotoAspect? = .fourThree,
                 effects: FilmEffects = FilmEffects(), date: Date = Date()) throws -> Data {
        try autoreleasepool {
            guard let upright = CIImage(data: data, options: [
                .applyOrientationProperty: true,
                .toneMapHDRtoSDR: true,
                .expandToHDR: false
            ]), !upright.extent.isEmpty, !upright.extent.isInfinite else {
                throw FilmError.decode
            }
            let framed = aspect?.cropped(upright) ?? upright
            guard !framed.extent.isEmpty else { throw FilmError.decode }
            guard let rendered = renderIfAvailable(framed, stock: stock, effects: effects, date: date) else {
                throw FilmError.profileUnavailable
            }
            let output = rendered.settingProperties([:])
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            guard let jpeg = context.jpegRepresentation(of: output, colorSpace: outputColorSpace,
                                                        options: [quality: 0.95]) else {
                throw FilmError.encode
            }
            return jpeg
        }
    }

    private static func addBloom(to image: CIImage, shortSide: CGFloat, mist: Double) -> CIImage {
        // Keep both masks and blur passes at one quarter of the source width and height.
        let quarter = image.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        func diffuse(over base: CIImage, weights: CIVector, bias: CGFloat, sigma: CGFloat) -> CIImage {
            let mask = CIFilter.colorMatrix()
            mask.inputImage = quarter
            mask.rVector = weights
            mask.gVector = weights
            mask.bVector = weights
            mask.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
            guard let highlights = mask.outputImage else { return base }
            let clamp = CIFilter.colorClamp()
            clamp.inputImage = highlights
            guard let positive = clamp.outputImage else { return base }
            let halo = positive.clampedToExtent()
                .applyingGaussianBlur(sigma: max(0.75, sigma))
                .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
                .cropped(to: image.extent)
            let screen = CIFilter.screenBlendMode()
            screen.inputImage = halo
            screen.backgroundImage = base
            return screen.outputImage ?? base
        }
        // Preserve the original faint roll-off. Optional diffusion spreads light farther
        // from bright objects, without blurring the base image or lifting solid blacks.
        let base = diffuse(over: image, weights: CIVector(x: 0.034, y: 0.1144, z: 0.0116, w: 0),
                           bias: -0.1184, sigma: shortSide * 0.004)
        guard mist > 0 else { return base }
        let gain = CGFloat(mist) * 0.86
        let weights = CIVector(x: 0.2126 * gain, y: 0.7152 * gain, z: 0.0722 * gain, w: 0)
        return diffuse(over: base, weights: weights, bias: -0.61 * gain, sigma: shortSide * 0.010)
    }

    private static func makeGrain(amplitude: CGFloat) -> CIImage? {
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = CIFilter.randomGenerator().outputImage
        let noise = CIVector(x: 0, y: 0, z: 0, w: amplitude)
        matrix.rVector = noise
        matrix.gVector = noise
        matrix.bVector = noise
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        let bias = 0.5 - amplitude * 0.5
        matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 1)
        return matrix.outputImage
    }

    private enum FilmError: LocalizedError {
        case decode, profileUnavailable, preview, encode
        var errorDescription: String? {
            switch self {
            case .decode: return "无法读取这张照片。"
            case .profileUnavailable: return "所选胶卷暂不可用，未保存照片。"
            case .preview: return "无法生成预览，请重试。"
            case .encode: return "无法生成胶片照片，请重试。"
            }
        }
    }
}
