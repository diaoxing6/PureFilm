// macOS CLI integration test. Compile with FilmEffects, FilmEngine, FilmStock and
// PhotoAspect. Put Profiles beside the binary. Only synthetic images are used.
import CoreImage
import Foundation
import ImageIO
import Metal

func check(_ success: Bool, _ detail: String) {
    if !success {
        print("FAIL:", detail)
        exit(1)
    }
}

guard MTLCreateSystemDefaultDevice() != nil else {
    print("FAIL: Metal device required")
    exit(2)
}
let engine = FilmEngine.shared
let context = engine.context
let space = engine.outputColorSpace
check(FilmLibrary.shared.available.count == 11, "Missing LUTs")
let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 14, hour: 12))!
let plain = FilmEffects(grain: .off, mist: 0, intensity: 0, dateStamp: false)
let marked = FilmEffects(grain: .off, mist: 0, intensity: 0, dateStamp: true)
let sample = FilmEffects(grain: .coarse, mist: 0.8, intensity: 0.4, dateStamp: true)
let decoded = try JSONDecoder().decode(FilmEffects.self, from: JSONEncoder().encode(sample))
check(sample == decoded && FilmEffects() == FilmEffects(grain: .standard, mist: 0, intensity: 1, dateStamp: false),
      "Effect settings changed on round trip")

func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, width: Int = 1024, height: Int = 768) -> CIImage {
    let color = CIColor(red: r, green: g, blue: b, colorSpace: space)!
    return CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
}
func bytes(_ image: CIImage, in region: CGRect) -> [UInt8] {
    let rowBytes = Int(region.width) * 4
    var values = [UInt8](repeating: 0, count: rowBytes * Int(region.height))
    context.render(image, toBitmap: &values, rowBytes: rowBytes, bounds: region, format: .RGBA8, colorSpace: space)
    return values
}
func rgb(_ image: CIImage, _ x: Int, _ y: Int) -> [Int] {
    let values = bytes(image, in: CGRect(x: x, y: y, width: 1, height: 1))
    return values.prefix(3).map(Int.init)
}
func render(_ input: CIImage, _ effects: FilmEffects, day: Date = date) -> CIImage {
    engine.render(input, stock: .bleachBypass, effects: effects, date: day)
}

let mid = solid(0.5, 0.5, 0.5)
let patch = CGRect(x: 440, y: 312, width: 144, height: 144)
var previousNoise = -1.0
for level in GrainLevel.allCases {
    let pixels = bytes(render(mid, FilmEffects(grain: level)), in: patch)
    let values = stride(from: 0, to: pixels.count, by: 4).map { Double(pixels[$0]) }
    let mean = values.reduce(0, +) / Double(values.count)
    let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    print("Grain", level.rawValue, "σ", sqrt(variance))
    check(sqrt(variance) > previousNoise + 0.1, "Expected increasing grain levels")
    previousNoise = sqrt(variance)
}

let saturated = solid(0.18, 0.42, 0.74)
let steps = [0.0, 0.25, 0.75, 1].map { intensity in
    rgb(render(saturated, FilmEffects(grain: .off, intensity: intensity)), 512, 384)
}
print("Intensity 0, 25, 75, 100%", steps)
check(abs(steps[0][0] - 46) < 3 && abs(steps[0][2] - 189) < 3, "Zero must bypass the entire LUT")
check(abs(steps[0][2] - steps[3][2]) > 10, "No visible color change")
for (index, weight) in [0, 0.25, 0.75, 1].enumerated() {
    for channel in 0..<3 {
        let target = Double(steps[0][channel]) * (1 - weight) + Double(steps[3][channel]) * weight
        check(abs(target - Double(steps[index][channel])) < 3, "Nonlinear intensity blend")
    }
}

let dark = solid(0.04, 0.04, 0.04)
let light = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 512, height: 768)).composited(over: dark)
let bare = render(light, plain)
let soft = render(light, FilmEffects(grain: .off, mist: 1, intensity: 0))
let nearGain = rgb(soft, 526, 384)[0] - rgb(bare, 526, 384)[0]
let farGain = rgb(soft, 900, 384)[0] - rgb(bare, 900, 384)[0]
print("Black mist highlight spill", nearGain, "distant shadow lift", farGain)
check(nearGain > 8 && abs(farGain) <= 1, "Mist must diffuse nearby highlights only")

func stampCount(_ image: CIImage) -> Int {
    let e = image.extent
    let corner = CGRect(x: e.width * 0.66, y: 0, width: e.width * 0.34, height: e.height * 0.2).integral
    let pixels = bytes(image, in: corner)
    var count = 0
    for i in stride(from: 0, to: pixels.count, by: 4) {
        let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
        if r > 150 && r > g + 35 && g > b { count += 1 }
    }
    return count
}
let stamped = render(dark, marked)
check(stampCount(stamped) > 300 && stampCount(render(dark, plain)) == 0, "Date not at bottom right")
let shifted = dark.transformed(by: CGAffineTransform(translationX: 107, y: -53))
let shiftedPlate = render(shifted, marked).transformed(by: CGAffineTransform(translationX: -107, y: 53))
check(stampCount(shiftedPlate) > 300, "Shifted input misplaces stamp")
let corner = CGRect(x: 690, y: 0, width: 334, height: 140)
let first = bytes(stamped, in: corner)
let later = bytes(render(dark, marked, day: date.addingTimeInterval(3600)), in: corner)
let next = bytes(render(dark, marked, day: date.addingTimeInterval(86400)), in: corner)
check(first == later && first != next, "Date cache did not track the calendar day")
print("PASS: orange date placement, same-day repeat, date rollover, nonzero origin")

func jpeg(_ source: CIImage, orientation: Int) -> Data {
    let bitmap = context.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: space)!
    let bytes = NSMutableData()
    let out = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, bitmap, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    check(CGImageDestinationFinalize(out), "Creating input JPEG")
    return bytes as Data
}
func preview(_ input: Data, _ aspect: PhotoAspect?, before: Bool) throws -> CIImage {
    let bitmap = try engine.previewForImport(input, stock: .provia, aspect: aspect, effects: marked,
                                            date: date, original: before)
    check(max(bitmap.width, bitmap.height) <= 1536, "Preview size exceeded 1536 px")
    return CIImage(cgImage: bitmap)
}

for orientation in [1, 6, 8] {
    try autoreleasepool {
        let input = jpeg(solid(0.04, 0.04, 0.04, width: 2048, height: 1280), orientation: orientation)
        let original = try preview(input, nil, before: true)
        let processed = try preview(input, nil, before: false)
        let ext = original.extent
        check(ext == processed.extent && max(ext.width, ext.height) == 1536, "Preview before/after size")
        check((ext.width > ext.height) == (orientation == 1), "Thumbnail orientation")
        check(stampCount(original) == 0 && stampCount(processed) > 300, "Original comparison")
        for aspect: PhotoAspect? in [nil, .square, .sixteenNine] {
            let result = try engine.develop(input, stock: .provia, aspect: aspect, effects: marked, date: date)
            let photo = CIImage(data: result)!
            let source = CIImage(data: input, options: [.applyOrientationProperty: true])!
            let size = aspect?.cropRect(in: source.extent).size ?? source.extent.size
            check(photo.extent.size == size && stampCount(photo) > 300, "Crop/date export mismatch")
            let p = try preview(input, aspect, before: false)
            check(p.extent.width * size.height == p.extent.height * size.width && stampCount(p) > 300,
                  "Import preview aspect differs from export")
        }
        print("PASS: import EXIF", orientation, "original/edited, uncropped, square and 16:9")
    }
}
let tiny = jpeg(solid(0.1, 0.2, 0.3, width: 193, height: 81), orientation: 1)
let small = try preview(tiny, nil, before: false)
check(small.extent.size == CGSize(width: 193, height: 81), "Upscaled tiny image")
do {
    _ = try preview(Data([0, 1, 2]), nil, before: false)
    check(false, "Invalid image accepted")
} catch {
    print("PASS: tiny image, bad input rejected")
}
if CommandLine.arguments.contains("--48mp") {
    try autoreleasepool {
        let input = autoreleasepool {
            context.jpegRepresentation(of: solid(0.3, 0.5, 0.4, width: 8064, height: 6048),
                                       colorSpace: space, options: [:])!
        }
        let compact = try preview(input, nil, before: false)
        let result = try engine.develop(input, stock: .classicChrome, aspect: nil, effects: sample, date: date)
        let metadata = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(result as CFData, nil)!, 0, nil)! as NSDictionary
        check(metadata[kCGImagePropertyPixelWidth] as? Int == 8064 &&
              metadata[kCGImagePropertyPixelHeight] as? Int == 6048, "48 MP output dimensions")
        print("PASS: 48MP full-resolution export, preview", compact.extent.size)
    }
}
print("PASS: film effects")
