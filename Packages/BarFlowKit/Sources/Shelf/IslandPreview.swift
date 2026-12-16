import SwiftUI

/// The same backdrop and tiles as the live Island, drawn at Shelf size and scaled as one unit.
/// It plays at the live Shelf's own speed, so what it shows is what the Shelf does.
package struct IslandPreview: View {
    package static var pace: Double { IslandMotion.openingPace }
    /// Seconds one close-and-open replay takes, for callers that loop it.
    package static func replaySeconds(for motion: IslandMotion) -> (closing: Double, opening: Double) {
        let closing = motion.closingDelay + motion.closingSeconds + 0.15
        let opening = (max(motion.openingSeconds, motion.tileDelay(index: 3, count: 4) + 0.4)) * pace + 0.5
        return (closing, opening)
    }

    let motion: IslandMotion
    let closing: Bool
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(motion: IslandMotion, closing: Bool) {
        self.motion = motion
        self.closing = closing
    }

    package var body: some View {
        let visible = appeared && !closing
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14)
                .fill(.black)
                .frame(width: 132, height: 32)
            IslandBackdrop(size: CGSize(width: 248, height: 84), barHeight: 32,
                           notchWidth: 132, anchorX: 144, shrinking: false,
                           selected: motion, closing: closing)
            HStack(spacing: 10) {
                ForEach(Array(["moon.fill", "speaker.wave.2.fill", "wifi", "battery.75"].enumerated()), id: \.offset) { index, symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 23, weight: .medium))
                        .frame(width: 46, height: 44)
                        .background(.white.opacity(0.14), in: .rect(cornerRadius: 12))
                        .modifier(TileEntrance(index: index, count: 4, visible: visible))
                }
            }
            .foregroundStyle(.white)
            .environment(\.islandMotion, motion)
            .padding(.top, 52)
            .opacity(visible ? 1 : 0)
            .animation(visible ? Animation.linear(duration: 0.075).delay(reduceMotion ? 0 : motion.itemDelay).paced(Self.pace)
                               : .linear(duration: 0.075), value: visible)
        }
        .onAppear { appeared = true }
        .frame(width: 288, height: 144)
        .scaleEffect(0.56)
        .frame(width: 161, height: 81)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
