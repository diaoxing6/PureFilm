import Foundation

let classic: [ZoomStop] = [.mm28, .mm35, .mm50, .mm85]
let equivalent: [CGFloat] = [28, 35, 50, 85]
let standard: [ZoomStop] = [.ultraWide, .main, .two, .four, .eight]
precondition(ZoomStop.allCases.filter(\.isClassic) == classic)
precondition(classic.map(\.title) == ["28mm", "35mm", "50mm", "85mm"])
precondition(Set(ZoomStop.allCases.map(\.id)).count == ZoomStop.allCases.count)

func check(_ label: String, _ scale: ZoomScale, _ stops: [ZoomStop], _ factors: [CGFloat],
           classic classicStops: [ZoomStop] = [], mainFactor: CGFloat = 1) {
    precondition(scale.stops == stops + classicStops, label)
    precondition(stops.compactMap { scale[$0] } == factors, label)
    for stop in scale.stops { precondition(scale.preferred(stop) == stop) }
    for stop in classicStops {
        let mm = equivalent[classic.firstIndex(of: stop)!]
        precondition(abs(scale[stop]! - mm / 24 * mainFactor) < 0.000001, label)
    }
    print(label, scale.stops.map(\.title), scale.stops.compactMap { scale[$0] })
}

let triple = ZoomScale(minimum: 1, maximum: 40, displayMultiplier: 0.5, wideSwitch: 2,
                       teleSwitch: 8, secondaryNative: [4, 16])
check("triple", triple, standard, [1, 2, 4, 8, 16], classic: classic, mainFactor: 2)
precondition(triple[.mm50]! > triple[.two]!)
let legacy = ZoomScale(minimum: 1, maximum: 16, displayMultiplier: nil, wideSwitch: 2,
                       teleSwitch: 8, secondaryNative: [])
check("legacy", legacy, standard, [1, 2, 4, 8, 16], classic: classic, mainFactor: 2)
let dualWide = ZoomScale(minimum: 1, maximum: 10, displayMultiplier: 0.5, wideSwitch: 2,
                         teleSwitch: nil, secondaryNative: [4])
check("dual wide", dualWide, [.ultraWide, .main, .two], [1, 2, 4], classic: classic, mainFactor: 2)
precondition(dualWide.preferred(.eight) == .main)
let dual = ZoomScale(minimum: 1, maximum: 6, displayMultiplier: 1, wideSwitch: nil,
                     teleSwitch: 2, secondaryNative: [])
check("dual", dual, [.main, .two, .four], [1, 2, 4], classic: classic)
let wide = ZoomScale(minimum: 1, maximum: 1.9, displayMultiplier: nil, wideSwitch: nil,
                     teleSwitch: nil, secondaryNative: [])
check("fixed wide", wide, [.main], [1], classic: [.mm28, .mm35])
let constrained = ZoomScale(minimum: 2, maximum: 8.5, displayMultiplier: 0.5, wideSwitch: 2,
                            teleSwitch: 8.2, secondaryNative: [4, 16])
check("constrained", constrained, [.main, .two, .four], [2, 4, 8.2], classic: classic, mainFactor: 2)
let restricted = ZoomScale(minimum: 4, maximum: 4, displayMultiplier: .nan, wideSwitch: 2,
                           teleSwitch: 8, secondaryNative: [4, 16])
check("restricted", restricted, [.two], [4])
precondition(restricted.preferred(.main) == .two)
let invalid = ZoomScale(minimum: 5, maximum: 2, displayMultiplier: 0, wideSwitch: nil,
                        teleSwitch: nil, secondaryNative: [])
check("invalid", invalid, [], [])
precondition(invalid.preferred(.main) == nil)
let front = ZoomScale(selfieMinimum: 1, maximum: 8)
check("front", front, [.main], [1])
precondition(front.preferred(.mm35) == .main)
check("front constrained", ZoomScale(selfieMinimum: 1.2, maximum: 2), [.main], [1.2])
check("front invalid", ZoomScale(selfieMinimum: 4, maximum: 2), [], [])
print("PASS")
