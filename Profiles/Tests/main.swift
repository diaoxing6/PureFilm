// macOS command-line smoke test. Compile with FilmStock, LUT loader and FilmEngine.
// Place the application's LUT resources next to the executable as Bundle.main expects.
import CoreImage
import CoreGraphics
import ImageIO
import Metal
import Foundation

guard MTLCreateSystemDefaultDevice() != nil else {
    print("FAIL: the current process has no Metal device")
    exit(2)
}
let engine = FilmEngine.shared
let context = engine.context
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let stocks = Array(FilmStock.allCases)
var errors = [String]()
func check(_ condition: Bool, _ message: String) {
    if !condition { errors.append(message); print("FAIL: " + message) }
}

typealias Pixel = SIMD3<Double>
let gray = [0, 32, 64, 96, 128, 160, 192, 224, 255]
let colors: [Int] = [
    0xff0000, 0x00ff00, 0x0000ff, 0xffff00, 0x00ffff, 0xff00ff, 0xffaa00, 0x0055ff, 0x7f00ff,
    0xfed8b8, 0xb4795c, 0x714a38, 0x36a8c8, 0x6d8d56, 0x306f3e, 0xfefcb8, 0xf8b9b2, 0xc68e9c,
    0x180a08, 0x061c15, 0x0b0b22, 0xe8f6ff, 0xfff0dd, 0xddffec, 0xf43552, 0x6e394d, 0x544795
]
let chart = gray.map { $0 * 0x010101 } + colors
let columns = gray.count
let rows = chart.count / columns
func makeInput(width: Int, height: Int, orientation: Int) -> Data {
    let ctx = CGContext(data:nil, width:width, height:height, bitsPerComponent:8,
                        bytesPerRow:width*4, space:space, bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    // Quartz drawing coordinates and Core Image both start at bottom left.
    for (i, rgb) in chart.enumerated() {
        func ch(_ shift: Int) -> CGFloat { CGFloat((rgb >> shift) & 255) / 255 }
        ctx.setFillColor(red:ch(16), green:ch(8), blue:ch(0), alpha:1)
        ctx.fill(CGRect(x:(i % columns)*width/columns, y:(i / columns)*height/rows,
                        width:width/columns, height:height/rows))
    }
    let data = NSMutableData()
    let dst = CGImageDestinationCreateWithData(data,"public.jpeg" as CFString,1,nil)!
    CGImageDestinationAddImage(dst,ctx.makeImage()!,[
        kCGImagePropertyOrientation:orientation, kCGImageDestinationLossyCompressionQuality:1.0
    ] as CFDictionary)
    precondition(CGImageDestinationFinalize(dst))
    return data as Data
}

// Compare averaged RGB inside the central half of each patch, ignoring JPEG edges.
func samples(_ source: CIImage, orientation: Int = 1) -> [Pixel] {
    let image = orientation == 6 ? source.oriented(.left) : source
    let w = 576, h = 432
    let resized = image.transformed(by: CGAffineTransform(scaleX:CGFloat(w)/image.extent.width, y:CGFloat(h)/image.extent.height))
    var rgba = [UInt8](repeating:0,count:w*h*4)
    context.render(resized, toBitmap:&rgba, rowBytes:w*4, bounds:CGRect(x:0,y:0,width:w,height:h),
                   format:.RGBA8, colorSpace:space)
    let dx = w / columns, dy = h / rows
    return chart.indices.map { i in
        // Quartz drew the first row at the bottom, bitmap row zero is at the top.
        let x = i % columns * dx + dx/4, y = (rows - 1 - i / columns) * dy + dy/4
        var sum = Pixel.zero
        for v in y..<(y+dy/2) {
            for u in x..<(x+dx/2) {
                let k = 4*(v*w+u)
                sum += Pixel(Double(rgba[k]),Double(rgba[k+1]),Double(rgba[k+2]))
            }
        }
        return sum / Double((dx/2)*(dy/2))
    }
}
func distance(_ a:[Pixel], _ b:[Pixel]) -> (mean:Double, peak:Double) {
    var total = 0.0, peak = 0.0
    for (p,q) in zip(a,b) {
        for i in 0..<3 {
            let v = abs(p[i]-q[i])
            total += v
            peak = max(peak,v)
        }
    }
    return (total/Double(a.count*3),peak)
}
func luma(_ p:Pixel) -> Double { 0.2126*p.x + 0.7152*p.y + 0.0722*p.z }
func fmt(_ x:Double) -> String { String(format:"%.2f",x) }
func textRGB(_ p:Pixel) -> String { "\(Int(p.x.rounded()))/\(Int(p.y.rounded()))/\(Int(p.z.rounded()))" }
func validate(_ bytes:Data, width:Int, height:Int, label:String) -> CIImage {
    let src = CGImageSourceCreateWithData(bytes as CFData,nil)!
    let md = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as! [String:Any]
    let tag = md[kCGImagePropertyOrientation as String] as? Int ?? 1
    let w = md[kCGImagePropertyPixelWidth as String] as? Int
    let h = md[kCGImagePropertyPixelHeight as String] as? Int
    let profile = md[kCGImagePropertyProfileName as String] as? String ?? ""
    check(w==width && h==height && tag==1,"\(label) dimensions or EXIF orientation")
    check(profile.lowercased().contains("srgb"),"\(label) profile \(profile)")
    check((CGImageSourceGetType(src) as String?)=="public.jpeg","\(label) not JPEG")
    return CIImage(data:bytes)!
}

check(stocks.count==11,"Expected 11 stocks, found \(stocks.count)")
guard FilmLibrary.shared.available == stocks else {
    let missing = stocks.filter { !FilmLibrary.shared.available.contains($0) }
    print("FAIL: missing profiles", missing.map(\.rawValue))
    exit(1)
}
let jpeg = makeInput(width:1152,height:864,orientation:1)
let upright = CIImage(data:jpeg,options:[.applyOrientationProperty:true])!
let baseline = samples(upright)
check(luma(baseline[0])<3 && luma(baseline[8])>252 && baseline[9].x>248,"Unexpected chart orientation")
var outputs = [(name:String, values:[Pixel])]()
for stock in stocks {
    try autoreleasepool {
        let name = String(describing:stock.rawValue)
        let preview = engine.render(upright,stock:stock)
        check(preview.extent == upright.extent,"\(name) preview extent changed")
        let values = samples(preview)
        let developed = try engine.develop(jpeg,stock:stock)
        let still = samples(validate(developed,width:1152,height:864,label:name))
        let delta = distance(values,still)
        let l = still.prefix(columns).map(luma)
        let ramp = l.map { String(Int($0.rounded())) }.joined(separator:",")
        let change = distance(still,baseline)
        print("\(name) gray=[\(ramp)] skin=\(textRGB(still[18])) cream=\(textRGB(still[24])) inputΔ=\(fmt(change.mean)) preview↔jpeg μ/max=\(fmt(delta.mean))/\(fmt(delta.peak))")
        check(delta.mean<3 && delta.peak<9,"\(name) preview/export mismatch")
        check(l[0]<70 && l[8]>185 && l[8]-l[0]>135,"\(name) insufficient tonal range")
        check(l[2]-l[0]>12 && l[8]-l[6]>6,"\(name) crushed shadows or clipped highlights")
        check(zip(l,l.dropFirst()).allSatisfy { $1 >= $0-3 },"\(name) gray reversal")
        check(still[9].x > still[9].z+30 && still[11].z > still[11].x+30,"\(name) swapped red/blue")
        check(still[30...32].map(luma).min()! > 150 && still[27...29].map(luma).max()! < 90,"\(name) colored highlight/shadow failure")
        outputs.append((name,still))
    }
}
var closest = Double.infinity, pair = "", pairs = 0
for i in outputs.indices {
    for j in 0..<i {
        let value = distance(outputs[i].values,outputs[j].values)
        let label = outputs[i].name + " / " + outputs[j].name
        if value.mean<closest { closest=value.mean; pair=label }
        check(value.mean>0.15 && value.peak>1,"Possibly identical recipes: \(label)")
        pairs+=1
    }
}
print("Pairs: \(pairs), closest: \(pair) mean RGB Δ=\(fmt(closest)) (8-bit levels)")
for orientation in [1,6] {
    let input = autoreleasepool { makeInput(width:4032,height:3024,orientation:orientation) }
    let w = orientation==6 ? 3024 : 4032, h = orientation==6 ? 4032 : 3024
    var times = [Double](), worst = 0.0
    for (i,stock) in stocks.enumerated() {
        try autoreleasepool {
            let t0=Date()
            let bytes = try engine.develop(input,stock:stock)
            times.append(-t0.timeIntervalSinceNow*1000)
            let label = "\(stock.rawValue) \(w)×\(h)"
            let image = validate(bytes,width:w,height:h,label:label)
            let d = distance(samples(image,orientation:orientation),outputs[i].values)
            worst = max(worst,d.mean)
            check(d.mean<5 && d.peak<18,"\(label) 12MP mismatch μ/max=\(fmt(d.mean))/\(fmt(d.peak))")
        }
    }
    print("EXIF \(orientation) → \(w)×\(h) × \(times.count) worst mean Δ=\(fmt(worst)) develop ms \(fmt(times.min() ?? 0))..\(fmt(times.max() ?? 0))")
}
if !errors.isEmpty { print("FAIL \(errors.count) checks"); exit(1) }
print("PASS: all stocks, 36 patches, JPEG profile, gray/primary tests, 12MP landscape and portrait")
