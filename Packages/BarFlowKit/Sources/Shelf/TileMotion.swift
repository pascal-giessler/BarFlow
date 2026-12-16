import ItemIdentity
import SwiftUI

struct TilePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !reduceMotion
        configuration.label
            .brightness(configuration.isPressed ? 0.1 : 0)
            .scaleEffect(x: pressed ? 0.96 : 1, y: pressed ? 0.93 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: pressed)
    }
}

/// Signed distance in the current line only. Hover tracking stays on the
/// original cell so the deflection cannot push its hit area off the pointer.
struct TileHover: ViewModifier {
    let distance: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let over = distance == 0
        let lift = !reduceMotion && over
        let shift = !reduceMotion && abs(distance ?? 0) == 1 ? CGFloat(distance ?? 0) * 2 : 0
        content
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(over ? 0.09 : 0))
                    .allowsHitTesting(false)
            }
            .scaleEffect(lift ? 1.065 : 1)
            .offset(x: shift, y: lift ? -1.5 : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: distance)
    }
}

extension EnvironmentValues {
    @Entry var islandMotion: IslandMotion = .liquid
    /// Stretches the opening, never the closing. The live Shelf and the Settings preview share it,
    /// so a preview shows exactly what the Shelf will do.
    @Entry var islandMotionPace: Double = IslandMotion.openingPace
}

extension Animation {
    /// Stretch an animation, including its delay, by the environment's pace.
    func paced(_ pace: Double) -> Animation { pace == 1 ? self : speed(1 / pace) }
}

/// Stagger only the first few cells. A long Shelf must be ready as soon as a short one.
struct TileEntrance: ViewModifier {
    let index: Int
    var count = 10
    let visible: Bool
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandMotionPace) private var pace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let tucked = !visible && !reduceMotion
        let start = tucked ? motion.tileStart(index: index, count: count) : IslandMotion.TileStart()
        content
            .rotation3DEffect(.degrees(start.fold), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.6)
            .scaleEffect(start.scale, anchor: motion == .spring || motion == .ripple ? .center : .top)
            .offset(start.offset)
            .blur(radius: start.blur)
            .opacity(visible || reduceMotion ? 1 : 0)
            .animation(reduceMotion ? nil : visible
                       ? Self.entrance(for: motion).delay(motion.tileDelay(index: index, count: count)).paced(pace)
                       : Animation.easeIn(duration: 0.065), value: visible)
    }

    static func entrance(for motion: IslandMotion) -> Animation {
        switch motion {
        case .liquid: .bouncy(duration: 0.3)
        case .morph: .smooth(duration: 0.34)
        case .spring: .spring(duration: 0.5, bounce: 0.5)
        case .unfold: .snappy(duration: 0.34)
        case .ripple: .bouncy(duration: 0.38, extraBounce: 0.1)
        case .fade: .linear(duration: 0.12)
        }
    }
}

extension View {
    @ViewBuilder func tilePosition(_ key: ItemKey, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: key, in: namespace, properties: .position)
        } else {
            self
        }
    }
}
