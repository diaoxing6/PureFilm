// macOS integration test. Compile with PhotoAspect, FilmStock and FilmEngine.
// Copy the app's Profiles directory next to the executable. No camera or photo access.
import CoreImage
import Foundation
import ImageIO
import Metal

func check(_ ok: Bool, _ message: @autoclosure () -> String) {
    guard ok else {
        print("FAIL: " + message())
        exit(1)
    }
}

// Reference dimensions for a 4032 × 3024 capture, independent of PhotoAspect's math.
let expected: [String: (Int, Int)] = [
    "4:3": (4032, 3024), "3:2": (4032, 2688), "1:1": (3024, 3024),
    "5:4": (3780, 3024), "16:9": (4032, 2268)
]
let aspects = PhotoAspect.allCases
check(Set(aspects.map(\.rawValue)) == Set(expected.keys), "Unexpected set of frame ratios")

let inputs = [
    CGRect(x: 0, y: 0, width: 4032, height: 3024),
    CGRect(x: 0, y: 0, width: 3024, height: 4032),
    CGRect(x: -39, y: 83, width: 1920, height: 1080),
    CGRect(x: 101, y: -305, width: 1080, height: 1920),
    CGRect(x: -24, y: -100, width: 1013, height: 709),
    CGRect(x: 51, y: 30, width: 709, height: 1013),
    CGRect(x: 11, y: 59, width: 1024, height: 1024),
    CGRect(x: -401, y: -599, width: 8064, height: 6048)
]
for aspect in aspects {
    let parts = aspect.rawValue.split(separator: ":").map { CGFloat(Int($0)!) }
    for area in [CGSize(width: 440, height: 623), CGSize(width: 375, height: 453),
                 CGSize(width: 393, height: 534), CGSize(width: 430, height: 712)] {
        let view = aspect.viewfinderSize(fitting: area)
        let pixels = aspect.drawableSize(pixelWidth: view.width * 3)
        check(view.width <= area.width + 0.001 && view.height <= area.height + 0.001,
              "Overflow in \(area) for \(aspect)")
        check(abs(view.width * parts[0] - view.height * parts[1]) < 0.001, "View ratio mismatch")
        check(pixels.width * parts[0] == pixels.height * parts[1], "Metal drawable ratio mismatch")
        check(pixels.width <= 960 && pixels.height <= 1440 && pixels.width > 0, "Invalid drawable")
    }
    for extent in inputs {
        let frame = aspect.cropRect(in: extent)
        let label = "\(aspect.rawValue) in \(extent) → \(frame)"
        let w = extent.width >= extent.height ? parts[0] : parts[1]
        let h = extent.width >= extent.height ? parts[1] : parts[0]
        check(!frame.isEmpty && extent.contains(frame), "Crop out of bounds: \(label)")
        check(frame.integral == frame, "Non-integral pixels: \(label)")
        check(frame.width * h == frame.height * w, "Wrong aspect: \(label)")
        check(frame.width + w > extent.width || frame.height + h > extent.height,
              "Not the largest integer crop: \(label)")
        check(abs(frame.midX - extent.midX) <= 0.5 && abs(frame.midY - extent.midY) <= 0.5,
              "Crop off center: \(label)")
        let source = CIImage(color: .white).cropped(to: extent)
        let result = aspect.cropped(source)
        check(result.extent == CGRect(origin: .zero, size: frame.size), "Bad crop origin: \(label)")
    }
    for invalid in [CGRect.zero, .null, .infinite] {
        check(aspect.cropRect(in: invalid).isEmpty, "Invalid extent accepted: \(invalid)")
    }
}
print("PASS: \(inputs.count * aspects.count) geometry checks, including odd sizes and shifted origins")
print("PASS: \(4 * aspects.count) viewfinder and Metal drawable layouts")

guard MTLCreateSystemDefaultDevice() != nil else {
    print("FAIL: Metal required for JPEG integration checks")
    exit(2)
}
check(FilmLibrary.shared.available.contains(.provia), "Missing Provia reference profile")
let engine = FilmEngine.shared
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// Each potential crop border has a distinct colored marker at its midpoint.
// A black gap 64 px inward distinguishes a crop from a translated or stretched image.
// Coordinates are Core Image coordinates (bottom left origin).
enum Mark: String {
    case red, green, blue, yellow, white, black

    var channels: [Int] {
        switch self {
        case .red: return [1, 0, 0]
        case .green: return [0, 1, 0]
        case .blue: return [0, 0, 1]
        case .yellow: return [1, 1, 0]
        case .white: return [1, 1, 1]
        case .black: return [0, 0, 0]
        }
    }
}

func makeChart() -> CGImage {
    let extent = CGRect(x: 0, y: 0, width: 4032, height: 3024)
    var source = CIImage(color: .black).cropped(to: extent)
    func draw(_ mark: Mark, _ rect: CGRect) {
        let c = mark.channels.map { CGFloat($0) }
        let block = CIImage(color: CIColor(red: c[0], green: c[1], blue: c[2]))
        source = block.cropped(to: rect).composited(over: source)
    }
    for (w, h) in expected.values {
        let dx = (4032 - w) / 2, dy = (3024 - h) / 2
        draw(.red, CGRect(x: dx, y: 1432, width: 40, height: 160))
        draw(.green, CGRect(x: 4032 - dx - 40, y: 1432, width: 40, height: 160))
        draw(.blue, CGRect(x: 1936, y: 3024 - dy - 40, width: 160, height: 40))
        draw(.yellow, CGRect(x: 1936, y: dy, width: 160, height: 40))
    }
    draw(.white, CGRect(x: 1952, y: 1448, width: 128, height: 128))
    return engine.context.createCGImage(source, from: extent, format: .RGBA8, colorSpace: space)!
}

func encode(_ chart: CGImage, orientation: Int) -> Data {
    let bytes = NSMutableData()
    let target = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(target, chart, [
        kCGImagePropertyOrientation: orientation,
        kCGImageDestinationLossyCompressionQuality: 1.0
    ] as CFDictionary)
    check(CGImageDestinationFinalize(target), "Failed to create source JPEG")
    return bytes as Data
}

func verify(_ data: Data, width w: Int, height h: Int, edges: [Mark], label: String) {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
          let image = CIImage(data: data, options: [.applyOrientationProperty: false]) else {
        print("FAIL: Cannot decode \(label)")
        exit(1)
    }
    check((CGImageSourceGetType(src) as String?) == "public.jpeg", "\(label) expected JPEG")
    let profile = meta[kCGImagePropertyProfileName as String] as? String ?? ""
    check(profile.lowercased().contains("srgb"), "\(label) profile \(profile)")
    check((meta[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1, "\(label) retained orientation tag")
    check(image.extent == CGRect(x: 0, y: 0, width: w, height: h),
          "\(label) actual \(image.extent) expected \(w)×\(h)")

    func sample(_ x: Int, _ y: Int, _ expected: Mark) {
        let patch = CGRect(x: x - 8, y: y - 8, width: 16, height: 16)
        var rgba = [UInt8](repeating: 0, count: 16 * 16 * 4)
        engine.context.render(image, toBitmap: &rgba, rowBytes: 16 * 4,
                              bounds: patch, format: .RGBA8, colorSpace: space)
        let rgb = (0..<3).map { c in
            stride(from: c, to: rgba.count, by: 4).reduce(0) { $0 + Int(rgba[$1]) } / 256
        }
        let match = zip(rgb, expected.channels).allSatisfy { value, high in
            high == 1 ? value > 145 : value < 112
        }
        check(match, "\(label) (\(x),\(y)) expected \(expected.rawValue), got \(rgb)")
    }
    sample(w/2, h/2, .white)
    for offset in [20, 64] {
        let marks = offset == 20 ? edges : Array(repeating: Mark.black, count: 4)
        sample(offset, h/2, marks[0])
        sample(w - offset, h/2, marks[1])
        sample(w/2, h - offset, marks[2])
        sample(w/2, offset, marks[3])
    }
    print("PASS: \(label) → \(w)×\(h), sRGB JPEG, center, four edges and gaps")
}

let chart = makeChart()
// Expected marker order is left, right, top, bottom after EXIF normalization.
let rotations: [(Int, [Mark])] = [
    (1, [.red, .green, .blue, .yellow]),
    (3, [.green, .red, .yellow, .blue]),
    (6, [.yellow, .blue, .red, .green]),
    (8, [.blue, .yellow, .green, .red])
]
for (orientation, markers) in rotations {
    let input = encode(chart, orientation: orientation)
    for aspect in aspects {
        try autoreleasepool {
            let (long, short) = expected[aspect.rawValue]!
            let (w, h) = orientation <= 4 ? (long, short) : (short, long)
            let output = try engine.develop(input, stock: .provia, aspect: aspect)
            verify(output, width: w, height: h, edges: markers, label: "\(aspect.rawValue) EXIF \(orientation)")
        }
    }
}
print("PASS: \(aspects.count * rotations.count) full-size exports from 4032×3024 test images")
