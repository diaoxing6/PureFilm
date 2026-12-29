import CoreImage
import Foundation

/// Names always list the longer side first. Pixels follow the orientation of the source.
enum PhotoAspect: String, CaseIterable, Identifiable, Sendable {
    case fourThree = "4:3"
    case threeTwo = "3:2"
    case fiveFour = "5:4"
    case square = "1:1"
    case sixteenNine = "16:9"

    var id: String { rawValue }
    var name: String {
        switch self {
        case .fourThree: return "标准"
        case .threeTwo: return "经典胶片"
        case .fiveFour: return "人像"
        case .square: return "方形"
        case .sixteenNine: return "宽屏"
        }
    }

    private var sides: (long: CGFloat, short: CGFloat) {
        switch self {
        case .fourThree: return (4, 3)
        case .threeTwo: return (3, 2)
        case .fiveFour: return (5, 4)
        case .square: return (1, 1)
        case .sixteenNine: return (16, 9)
        }
    }

    // The UI stays portrait when the user turns the phone.
    func viewfinderSize(fitting area: CGSize) -> CGSize {
        let unit = max(0, min(area.width / sides.short, area.height / sides.long))
        return CGSize(width: unit * sides.short, height: unit * sides.long)
    }

    func drawableSize(pixelWidth: CGFloat) -> CGSize {
        let unit = max(1, floor(min(min(pixelWidth, 960) / sides.short, 1440 / sides.long)))
        return CGSize(width: unit * sides.short, height: unit * sides.long)
    }

    /// Largest exact whole-pixel rectangle, centered to within half a pixel.
    func cropRect(in extent: CGRect, portraitPreview: Bool = false) -> CGRect {
        guard !extent.isEmpty, !extent.isInfinite, !extent.isNull else { return .zero }
        let landscape = !portraitPreview && extent.width >= extent.height
        let x = landscape ? sides.long : sides.short
        let y = landscape ? sides.short : sides.long
        let unit = floor(min(extent.width / x, extent.height / y))
        guard unit >= 1 else { return .zero }
        let width = x * unit, height = y * unit
        return CGRect(x: extent.minX + floor((extent.width - width) / 2),
                      y: extent.minY + floor((extent.height - height) / 2),
                      width: width, height: height)
    }

    /// Rebase before bloom, grain and vignette to keep all effects centered on the chosen frame.
    func cropped(_ image: CIImage, portraitPreview: Bool = false) -> CIImage {
        let rect = cropRect(in: image.extent, portraitPreview: portraitPreview)
        guard !rect.isEmpty else { return .empty() }
        if rect == image.extent && rect.origin == .zero { return image }
        return image.cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }
}
