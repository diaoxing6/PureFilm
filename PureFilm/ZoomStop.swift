import Foundation

/// Multipliers relative to the main lens, as shown to the photographer.
enum ZoomStop: CGFloat, CaseIterable, Identifiable, Sendable {
    case ultraWide = 0.5, main = 1, two = 2, four = 4, eight = 8
    // Approximate 35 mm equivalents referenced to the 24 mm main camera.
    case mm28 = 1.1666666666666667, mm35 = 1.4583333333333333
    case mm50 = 2.0833333333333335, mm85 = 3.5416666666666665

    var id: CGFloat { rawValue }
    var isClassic: Bool {
        switch self {
        case .mm28, .mm35, .mm50, .mm85: return true
        default: return false
        }
    }
    var title: String {
        if isClassic { return "\(Int((rawValue * 24).rounded()))mm" }
        return self == .ultraWide ? "0.5×" : "\(Int(rawValue))×"
    }
}

/// The raw zoom of a virtual camera starts at its widest constituent, not at 1× on the UI.
struct ZoomScale {
    private let factors: [ZoomStop: CGFloat]
    var stops: [ZoomStop] { ZoomStop.allCases.filter { factors[$0] != nil } }
    subscript(_ stop: ZoomStop) -> CGFloat? { factors[stop] }

    init(selfieMinimum minimum: CGFloat, maximum: CGFloat) {
        // Expose a single stop even when the front camera supports digital zoom.
        let factor = max(1, minimum)
        factors = minimum.isFinite && maximum.isFinite && factor <= maximum ? [.main: factor] : [:]
    }

    init(minimum: CGFloat, maximum: CGFloat, displayMultiplier: CGFloat?,
         wideSwitch: CGFloat?, teleSwitch: CGFloat?, secondaryNative: [CGFloat]) {
        let hasUltra = wideSwitch.map { $0.isFinite && $0 > 1 } ?? false
        let main = hasUltra ? (wideSwitch ?? 1) : 1
        // On iOS 17, infer the display scale from the first main-camera handoff.
        let multiplier = displayMultiplier.flatMap { value -> CGFloat? in
            guard value.isFinite, value > 0, abs(value * main - 1) <= 0.05 else { return nil }
            return value
        } ?? (1 / main)
        var map = [ZoomStop: CGFloat]()
        let native = [CGFloat(1), main] + [teleSwitch].compactMap { $0 } + secondaryNative
        for stop in ZoomStop.allCases {
            if stop.isClassic {
                // Keep 50 mm distinct from the native 48 mm (2×) crop.
                let factor = (map[.main] ?? main) * stop.rawValue
                if factor.isFinite, factor >= minimum, factor <= maximum { map[stop] = factor }
                continue
            }
            if stop == .ultraWide && !hasUltra { continue }
            if (stop == .four || stop == .eight) && teleSwitch == nil { continue }
            let target = stop.rawValue / multiplier
            // Prefer actual lens handoff and sensor-crop factors over rounded labels.
            let nearby = native.filter {
                $0.isFinite && $0 >= minimum && $0 <= maximum && abs($0 - target) <= target * 0.05
            }.min { abs($0 - target) < abs($1 - target) }
            let factor = stop == .ultraWide ? 1 : (nearby ?? target)
            guard factor.isFinite, factor >= 1, factor >= minimum, factor <= maximum else { continue }
            map[stop] = factor
        }
        factors = map
    }

    func preferred(_ stop: ZoomStop) -> ZoomStop? {
        if factors[stop] != nil { return stop }
        return factors[.main] != nil ? .main : stops.first
    }
}
