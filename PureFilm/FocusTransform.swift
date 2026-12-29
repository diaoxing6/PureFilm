import Foundation
import ImageIO

/// Invert the crop and the EXIF transform, using UIKit's top-left coordinate system.
struct FocusTransform {
    let extent: CGRect
    let orientation: CGImagePropertyOrientation

    func sensorPoint(_ location: CGPoint, size: CGSize, aspect: PhotoAspect) -> CGPoint? {
        guard size.width > 0, size.height > 0, !extent.isEmpty else { return nil }
        let rect = aspect.cropRect(in: extent, portraitPreview: true)
        guard !rect.isEmpty else { return nil }
        let u = (rect.minX - extent.minX + min(1, max(0, location.x / size.width)) * rect.width) / extent.width
        let v = (extent.maxY - rect.maxY + min(1, max(0, location.y / size.height)) * rect.height) / extent.height
        switch orientation {
        case .up: return CGPoint(x: u, y: v)
        case .upMirrored: return CGPoint(x: 1 - u, y: v)
        case .down: return CGPoint(x: 1 - u, y: 1 - v)
        case .downMirrored: return CGPoint(x: u, y: 1 - v)
        case .leftMirrored: return CGPoint(x: v, y: u)
        case .right: return CGPoint(x: v, y: 1 - u)
        case .rightMirrored: return CGPoint(x: 1 - v, y: 1 - u)
        case .left: return CGPoint(x: 1 - v, y: u)
        @unknown default: return nil
        }
    }
}
