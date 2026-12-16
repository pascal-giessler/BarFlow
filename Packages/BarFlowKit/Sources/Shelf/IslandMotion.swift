import Foundation

public enum IslandMotion: String, CaseIterable, Sendable {
    case liquid, morph, spring, unfold, ripple, fade

    init(reduceMotion: Bool, selected: Self = .liquid) {
        self = reduceMotion ? .fade : selected
    }

    package var title: String {
        switch self {
        case .liquid: "Liquid"
        case .morph: "Dynamic Island"
        case .spring: "Spring pop"
        case .unfold: "Unfold"
        case .ripple: "Ripple"
        case .fade: "Fade"
        }
    }

    /// How much the base opening timings below are stretched, on the live Shelf and in the
    /// Settings preview alike. At 1 the motions were over before they could be told apart.
    package static let openingPace: Double = 2

    var openingSeconds: Double {
        switch self {
        case .liquid: 0.34
        case .morph: 0.32
        case .spring: 0.40
        case .unfold: 0.30
        case .ripple: 0.38
        case .fade: 0.12
        }
    }

    var itemDelay: Double {
        switch self {
        case .fade: 0
        case .ripple: 0.13
        default: 0.105
        }
    }

    /// Where a tile starts before it settles. Each motion has its own choreography, so the
    /// choice is visible on the tiles too, not only in the backdrop's outline.
    struct TileStart: Equatable, CustomStringConvertible {
        var scale: CGFloat = 1
        var offset: CGSize = .zero
        var blur: CGFloat = 0
        /// Degrees around the tile's top edge, as a card folding down.
        var fold: Double = 0

        var description: String { "s\(scale) o\(offset.width),\(offset.height) b\(blur) f\(fold)" }
    }

    func tileStart(index: Int, count: Int) -> TileStart {
        switch self {
        case .liquid: TileStart(scale: 0.74, offset: CGSize(width: 0, height: -8))
        case .morph: TileStart(scale: 0.6, offset: CGSize(width: 0, height: -14), blur: 6)
        case .spring: TileStart(scale: 0.3)
        case .unfold: TileStart(offset: CGSize(width: 0, height: -10), fold: -80)
        case .ripple:
            // Tiles nearer the centre start closer to full size.
            TileStart(scale: 0.45 + 0.05 * CGFloat(min(3, distanceFromCentre(index, count))))
        case .fade: TileStart()
        }
    }

    /// Seconds after the backdrop starts. Only the first ten cells stagger.
    func tileDelay(index: Int, count: Int) -> Double {
        let position = Double(min(index, 9))
        switch self {
        case .liquid: return itemDelay + 0.008 * position
        case .morph: return itemDelay + 0.02
        case .spring: return itemDelay + 0.035 * position
        case .unfold: return itemDelay + 0.045 * position
        case .ripple: return itemDelay + 0.05 * Double(min(9, distanceFromCentre(index, count)))
        case .fade: return 0
        }
    }

    private func distanceFromCentre(_ index: Int, _ count: Int) -> Int {
        let visible = max(1, min(count, 10))
        return abs(min(index, 9) * 2 - (visible - 1)) / 2
    }

    var closingSeconds: Double { self == .fade ? 0.075 : 0.175 }
    var closingDelay: Double { self == .fade ? 0 : 0.055 }
    var closingDuration: Duration { .seconds(closingSeconds + closingDelay + 0.02) }

    struct Frame: Equatable {
        var bounds: CGRect
        var radius: CGFloat
        var opacity: Double = 1
        var ringRadius: CGFloat = 0
        var ringOpacity: Double = 0
        var dropProgress: CGFloat?
    }

    /// The same path runs backwards on dismissal. Coordinates start at the display edge.
    func frame(at progress: CGFloat, opening: Bool, body: CGRect, anchor: CGFloat, notch: CGFloat?) -> Frame {
        let phase = opening ? progress : 1 - progress
        let t = min(1, max(0, phase))
        let ease = 1 - pow(1 - t, 3)
        let radius = min(20, body.height / 2, body.width / 2)
        var frame = Frame(bounds: body, radius: radius)
        func interpolate(from start: CGRect, by amount: CGFloat) -> CGRect {
            CGRect(x: start.minX + (body.minX - start.minX) * amount,
                   y: start.minY + (body.minY - start.minY) * amount,
                   width: start.width + (body.width - start.width) * amount,
                   height: start.height + (body.height - start.height) * amount)
        }
        let root = CGPoint(x: anchor, y: notch == nil ? 0 : body.minY - 5)
        switch self {
        case .liquid:
            // Preserve the spring's overshoot for the shoulder and bottom of the ink drop.
            frame.dropProgress = phase
        case .fade:
            frame.dropProgress = 1
            frame.opacity = t
        case .morph:
            let width = notch.map { max(1, $0 - 18) } ?? min(64, body.width)
            let height = max(0, root.y)
            let seed = CGRect(x: anchor - width / 2, y: 0, width: width, height: height)
            frame.bounds = interpolate(from: seed, by: ease)
            frame.radius = radius + (frame.bounds.height / 2 - radius) * (1 - ease)
        case .spring:
            // Cubic ease to a small overshoot, then settle without a velocity jump.
            let rise = min(1, t / 0.58)
            let settle = max(0, (t - 0.58) / 0.42)
            let overshoot = min(0.032, 8 / max(1, body.maxY, body.width / 2))
            let amount = (1 + overshoot) * (1 - pow(1 - rise, 3)) - overshoot * settle * settle * (3 - 2 * settle)
            frame.bounds = interpolate(from: CGRect(origin: root, size: .zero), by: amount)
            frame.radius = radius * amount
        case .unfold:
            frame.bounds.size.height *= ease
            frame.radius = min(radius, frame.bounds.height / 2)
        case .ripple:
            frame.bounds = interpolate(from: CGRect(origin: root, size: .zero), by: ease)
            frame.radius = radius * ease
            frame.ringRadius = hypot(body.width / 2, body.height) * t
            frame.ringOpacity = 0.42 * 4 * t * (1 - t)
        }
        return frame
    }
}
