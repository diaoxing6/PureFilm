import Foundation

enum FilmStock: String, CaseIterable, Identifiable, Sendable {
    case provia, classicChrome, classicNeg, nostalgicNeg
    case velvia, astia, proNegStd, proNegHi, eterna, realaAce, bleachBypass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .provia: return "Provia"
        case .classicChrome: return "Classic Chrome"
        case .classicNeg: return "Classic Neg"
        case .nostalgicNeg: return "Nostalgic Neg"
        case .velvia: return "Velvia"
        case .astia: return "Astia"
        case .proNegStd: return "Pro Neg. Std"
        case .proNegHi: return "Pro Neg. Hi"
        case .eterna: return "Eterna"
        case .realaAce: return "Reala Ace"
        case .bleachBypass: return "Bleach Bypass"
        }
    }

    var subtitle: String {
        switch self {
        case .provia: return "色彩均衡，适合日常与旅行"
        case .classicChrome: return "低饱和、深阴影，适合街头纪实"
        case .classicNeg: return "冷暖分明，适合街角与光影"
        case .nostalgicNeg: return "琥珀色高光，适合午后和黄昏"
        case .velvia: return "色彩浓郁，适合蓝天、花草与山海"
        case .astia: return "肤色柔和，适合自然光人像"
        case .proNegStd: return "柔和低反差，适合窗边人像"
        case .proNegHi: return "明暗鲜明，适合户外人像"
        case .eterna: return "饱和度低、阴影柔和，适合电影感画面"
        case .realaAce: return "色调自然，适合建筑和日常记录"
        case .bleachBypass: return "低彩度、强反差，适合金属与工业场景"
        }
    }
}

/// The abpy source files are kept under Profiles/Source, next to the project.
/// All 32³ RGB nodes are retained in the app, with alpha=1 added for Core Image.
struct FilmLibrary: Sendable {
    static let shared = FilmLibrary()
    static let dimension = 32
    let tables: [FilmStock: Data]
    let inputCurve: Data?
    let available: [FilmStock]

    init(bundle: Bundle = .main) {
        var loaded = [FilmStock: Data]()
        let n = Self.dimension
        for film in FilmStock.allCases {
            let url = bundle.url(forResource: film.id, withExtension: "pflut")
                ?? bundle.url(forResource: film.id, withExtension: "pflut", subdirectory: "Profiles")
            guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  data.count == n * n * n * MemoryLayout<Float>.stride * 4 else { continue }
            loaded[film] = data
        }
        // Without the shared anchor, do not silently feed finished JPEGs into a RAW look.
        inputCurve = loaded[.provia].flatMap(Self.makeInputCurve)
        if inputCurve == nil { loaded.removeAll() }
        tables = loaded
        available = FilmStock.allCases.filter { loaded[$0] != nil }
    }

    // abpy's direct sRGB tables expect *linear contrast* before the look.
    // Compensate for the phone's existing tone rendering using the same monotone
    // Provia gray ramp for every stock. This is a display-referred approximation.
    private static func makeInputCurve(provia: Data) -> Data? {
        let n = dimension
        var ramp = [Float]()
        for i in 0..<n {
            let base = i * (n * n + n + 1) * 4
            let y: Float = provia.withUnsafeBytes { bytes in
                let p = bytes.bindMemory(to: Float.self)
                return 0.2126 * p[base] + 0.7152 * p[base + 1] + 0.0722 * p[base + 2]
            }
            guard y.isFinite, (0...1).contains(y) else { return nil }
            // A small linear part keeps a soft shoulder and bounds the inverse slope.
            let point = 0.90 * y + 0.10 * Float(i) / Float(n - 1)
            guard point > (ramp.last ?? -1) else { return nil }
            ramp.append(point)
        }
        ramp[0] = 0
        ramp[n - 1] = 1
        var curve = [Float]()
        curve.reserveCapacity(1024 * 3)
        var hi = 1
        for j in 0..<1024 {
            let x = Float(j) / 1023
            while hi < n - 1 && x > ramp[hi] { hi += 1 }
            let f = (x - ramp[hi - 1]) / (ramp[hi] - ramp[hi - 1])
            let v = (Float(hi - 1) + f) / Float(n - 1)
            curve.append(v)
            curve.append(v)
            curve.append(v)
        }
        return curve.withUnsafeBytes { Data($0) }
    }
}
