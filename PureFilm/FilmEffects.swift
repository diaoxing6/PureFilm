import CoreImage
import Foundation

enum GrainLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, fine, standard, coarse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .fine: return "细腻"
        case .standard: return "标准"
        case .coarse: return "粗颗粒"
        }
    }

    var amplitude: CGFloat {
        switch self {
        case .off: return 0
        case .fine: return 0.042
        case .standard: return 0.085
        case .coarse: return 0.17
        }
    }

    func scale(shortSide: CGFloat) -> CGFloat {
        switch self {
        case .off: return 1
        case .fine: return max(1, shortSide / 3200)
        case .standard: return max(1, shortSide / 2200)
        case .coarse: return max(1.65, shortSide / 1250)
        }
    }
}

/// Value semantics allow a shot to keep its own settings while the next one is framed.
struct FilmEffects: Codable, Equatable, Sendable {
    var grain: GrainLevel = .standard
    var mist: Double = 0
    var intensity: Double = 1
    var dateStamp: Bool = false
}

/// Fixed-width seven-segment numerals, independent of installed fonts and device locale.
/// Cache the small transparent plate by local calendar date, never an entire photo.
final class DateBack: @unchecked Sendable {
    private let plates = NSCache<NSNumber, CIImage>()

    init() {
        plates.countLimit = 4
    }

    func overlay(on image: CIImage, date: Date) -> CIImage {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return image }
        let code = (year % 100) * 10000 + month * 100 + day
        let key = NSNumber(value: code)
        let plate: CIImage
        if let cached = plates.object(forKey: key) {
            plate = cached
        } else {
            guard let drawn = Self.drawPlate(code) else { return image }
            plates.setObject(drawn, forKey: key)
            plate = drawn
        }

        let rect = image.extent
        let short = min(rect.width, rect.height)
        let width = min(rect.width * 0.225, short * 0.29)
        let scale = width / plate.extent.width
        let inset = short * 0.032
        // Core Image's origin is at bottom left. Place the stamp after the final crop.
        let placement = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: rect.maxX - inset - width, ty: rect.minY + inset)
        let stamp = plate.transformed(by: placement, highQualityDownsample: true)
        return stamp.composited(over: image).cropped(to: rect)
    }

    private static func drawPlate(_ code: Int) -> CIImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: 1088, height: 304, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.scaleBy(x: 2, y: 2)

        // Segments in clockwise order from the top, with the middle bar last.
        let segments: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (12, 126, 48, 126), (55, 118, 55, 84), (55, 68, 55, 34),
            (48, 26, 12, 26), (5, 34, 5, 68), (5, 84, 5, 118), (12, 76, 48, 76)
        ]
        let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]
        let path = CGMutablePath()
        for (i, divisor) in [100000, 10000, 1000, 100, 10, 1].enumerated() {
            let digit = code / divisor % 10
            let origin = CGFloat(25 + i * 76 + (i / 2) * 27)
            for (bit, segment) in segments.enumerated() where masks[digit] & (1 << bit) != 0 {
                path.move(to: CGPoint(x: origin + segment.0, y: segment.1))
                path.addLine(to: CGPoint(x: origin + segment.2, y: segment.3))
            }
        }
        g.setLineCap(.round)
        func expose(_ width: CGFloat, _ color: CGColor, blur: CGFloat, glow: CGColor) {
            g.setShadow(offset: .zero, blur: blur, color: glow)
            g.setStrokeColor(color)
            g.setLineWidth(width)
            g.addPath(path)
            g.strokePath()
        }
        expose(10, CGColor(srgbRed: 1, green: 0.18, blue: 0.01, alpha: 0.96), blur: 22,
               glow: CGColor(srgbRed: 1, green: 0.10, blue: 0, alpha: 0.85))
        expose(7, CGColor(srgbRed: 1, green: 0.57, blue: 0.17, alpha: 1), blur: 6,
               glow: CGColor(srgbRed: 0.85, green: 0.08, blue: 0, alpha: 0.94))
        guard let bitmap = g.makeImage() else { return nil }
        return CIImage(cgImage: bitmap)
    }
}
