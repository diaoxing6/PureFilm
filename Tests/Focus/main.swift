import ImageIO
import Foundation

// Projection back to the raw top-left sensor space must undo both mirror and crop.
var checks = 0
func near(_ actual: CGPoint?, _ expected: CGPoint) {
    guard let actual, abs(actual.x - expected.x) < 0.00001,
          abs(actual.y - expected.y) < 0.00001 else {
        fatalError("Expected \(expected), got \(String(describing: actual))")
    }
    checks += 1
}
let cases: [(CGImagePropertyOrientation, CGPoint)] = [
    (.up, .init(x: 0.2, y: 0.3)), (.upMirrored, .init(x: 0.8, y: 0.3)),
    (.down, .init(x: 0.8, y: 0.7)), (.downMirrored, .init(x: 0.2, y: 0.7)),
    (.right, .init(x: 0.3, y: 0.8)), (.leftMirrored, .init(x: 0.3, y: 0.2)),
    (.left, .init(x: 0.7, y: 0.2)), (.rightMirrored, .init(x: 0.7, y: 0.8))
]
let sensor = CGRect(x: -30, y: 10, width: 3024, height: 4032)
let size = CGSize(width: 300, height: 400)
for (orientation, expected) in cases {
    let transform = FocusTransform(extent: sensor, orientation: orientation)
    near(transform.sensorPoint(CGPoint(x: 60, y: 120), size: size, aspect: .fourThree), expected)
    for ratio in PhotoAspect.allCases {
        let view = ratio.viewfinderSize(fitting: size)
        near(transform.sensorPoint(CGPoint(x: view.width / 2, y: view.height / 2), size: view, aspect: ratio),
             CGPoint(x: 0.5, y: 0.5))
    }
}
let back = FocusTransform(extent: sensor, orientation: .right)
let front = FocusTransform(extent: sensor, orientation: .leftMirrored)
near(back.sensorPoint(.zero, size: size, aspect: .sixteenNine), .init(x: 0, y: 0.875))
near(front.sensorPoint(.zero, size: size, aspect: .sixteenNine), .init(x: 0, y: 0.125))
near(back.sensorPoint(.zero, size: size, aspect: .square), .init(x: 0.125, y: 1))
near(front.sensorPoint(.zero, size: size, aspect: .square), .init(x: 0.125, y: 0))
let square = CGRect(x: 0, y: 0, width: 4032, height: 4032)
precondition(PhotoAspect.fourThree.cropRect(in: square, portraitPreview: true).size == sensor.size)
precondition(back.sensorPoint(.zero, size: .zero, aspect: .square) == nil)
print("PASS: \(checks) projection checks, square preview and empty geometry")
