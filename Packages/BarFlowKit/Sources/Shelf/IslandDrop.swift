import SwiftUI

/// Local coordinates, measured down from the display edge. The two sides share
/// the same tangents at the throat, shoulders and rounded bottom of the drop.
struct IslandDrop: Shape {
    var progress: CGFloat
    var size: CGSize
    let barHeight: CGFloat
    let notchWidth: CGFloat?
    let anchorX: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGSize.AnimatableData> {
        get { .init(progress, size.animatableData) }
        set { progress = newValue.first; size.animatableData = newValue.second }
    }

    private var t: CGFloat { min(1, max(0, progress)) }
    private var sourceWidth: CGFloat {
        // Stay inside the rounded corners of the camera housing.
        notchWidth.map { max(0, $0 - min(18, $0 * 0.25)) } ?? min(64, size.width)
    }

    var neckWidth: CGFloat {
        let settled = min(sourceWidth * 0.54, size.width * 0.44)
        return sourceWidth + (settled - sourceWidth) * t
    }

    func path(in rect: CGRect) -> Path {
        let anchor = rect.minX + anchorX
        let start = notchWidth == nil ? 0 : max(0, barHeight - 8)
        let origin = CGRect(x: anchor - sourceWidth / 2, y: rect.minY, width: sourceWidth, height: start)
        guard t > 0 else { return notchWidth == nil ? Path() : Path(origin) }

        let spread = t * t * (3 - 2 * t)
        let bulge = 4 * t * (1 - t)
        let center = anchor + (rect.midX - anchor) * spread
        let neck = neckWidth / 2
        let half = max(neck, (sourceWidth + (size.width - sourceWidth) * spread) / 2)
        // A temporary stem on an external display retracts clear of the Menu bar.
        let top = notchWidth == nil ? barHeight * pow(t, 4) : 0
        let inset: CGFloat = notchWidth == nil ? 0 : 1
        let shoulder = start + (barHeight + inset - start) * t + min(17, size.height * 0.2) * bulge
        let stem = top + start
        let throat = stem + (shoulder - stem) * 0.55
        let depth = max(0, size.height - inset) * t + min(3, max(0, progress - 1) * size.height)
        let bottom = shoulder + depth
        let radius = min(20, half * 0.5, depth / 2, max(0, half - neck) * 0.72)
        // Mid-flight the entire shoulder bends. At rest the concavity
        // recedes to a small fillet and leaves a straight, quiet top edge.
        let room = max(0, half - neck - radius)
        let fillet = room * bulge + min(12, room * 0.75) * (1 - bulge)

        // A clamped window on a narrow display can be off centre. Keep the
        // attachment fixed and bend into the body rather than sliding the root.
        let rootOffset = anchor - center

        // Trace the right edge, then mirror its control points in reverse.
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: center + x, y: rect.minY + y)
        }
        let root = notchWidth == nil ? neck : sourceWidth / 2
        var path = Path()
        path.move(to: point(rootOffset - root, top))
        path.addLine(to: point(rootOffset + root, top))
        path.addLine(to: point(rootOffset + root, stem))
        path.addCurve(to: point(neck, throat),
                      control1: point(rootOffset + root, (stem + throat) / 2),
                      control2: point(neck, throat - (throat - stem) * 0.4))
        path.addQuadCurve(to: point(neck + fillet, shoulder), control: point(neck, shoulder))
        path.addLine(to: point(half - radius, shoulder))
        path.addQuadCurve(to: point(half, shoulder + radius), control: point(half, shoulder))
        path.addLine(to: point(half, bottom - radius))
        path.addQuadCurve(to: point(half - radius, bottom), control: point(half, bottom))
        path.addLine(to: point(-half + radius, bottom))
        path.addQuadCurve(to: point(-half, bottom - radius), control: point(-half, bottom))
        path.addLine(to: point(-half, shoulder + radius))
        path.addQuadCurve(to: point(-half + radius, shoulder), control: point(-half, shoulder))
        path.addLine(to: point(-neck - fillet, shoulder))
        path.addQuadCurve(to: point(-neck, throat), control: point(-neck, shoulder))
        path.addCurve(to: point(rootOffset - root, stem),
                      control1: point(-neck, throat - (throat - stem) * 0.4),
                      control2: point(rootOffset - root, (stem + throat) / 2))
        path.closeSubpath()
        return path
    }
}

struct IslandBackdrop: View {
    let size: CGSize
    let barHeight: CGFloat
    let notchWidth: CGFloat?
    let anchorX: CGFloat
    let shrinking: Bool
    let selected: IslandMotion
    var closing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.islandMotionPace) private var pace
    @State private var appeared = false

    var body: some View {
        let motion = IslandMotion(reduceMotion: reduceMotion, selected: selected)
        let open = appeared && !closing
        let entrance = motion == .liquid ? Animation.bouncy(duration: motion.openingSeconds)
                                        : .linear(duration: motion.openingSeconds)
        let exit = motion == .liquid ? Animation.smooth(duration: motion.closingSeconds)
                                     : .linear(duration: motion.closingSeconds)
        IslandInk(progress: open ? 1 : 0, size: size, barHeight: barHeight,
                  notchWidth: notchWidth, anchorX: anchorX, motion: motion)
            .animation(open ? entrance.paced(pace) : exit.delay(motion.closingDelay), value: open)
            .animation(shrinking && !reduceMotion ? .snappy(duration: 0.24) : nil, value: size)
            .onAppear { appeared = true }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// Animate the drawing, leaving the panel and all input coordinates stationary.
private struct IslandInk: View, Animatable {
    nonisolated var progress: CGFloat
    nonisolated var size: CGSize
    let barHeight: CGFloat
    let notchWidth: CGFloat?
    let anchorX: CGFloat
    let motion: IslandMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    nonisolated var animatableData: AnimatablePair<CGFloat, CGSize.AnimatableData> {
        get { .init(progress, size.animatableData) }
        set { progress = newValue.first; size.animatableData = newValue.second }
    }

    var body: some View {
        GeometryReader { proxy in
            let canvas = CGRect(origin: .zero, size: proxy.size)
            let body = CGRect(x: canvas.midX - size.width / 2, y: barHeight, width: size.width, height: size.height)
            let frame = motion.frame(at: progress, opening: true, body: body, anchor: anchorX, notch: notchWidth)
            let shape = frame.dropProgress.map {
                IslandDrop(progress: $0, size: size, barHeight: barHeight, notchWidth: notchWidth,
                           anchorX: anchorX).path(in: canvas)
            } ?? Path(roundedRect: frame.bounds, cornerRadius: frame.radius, style: .continuous)
            let edge = notchWidth == nil ? Color.primary : Color.white
            let intensity = min(1, max(0, progress))
            shape.fill(notchWidth == nil ? Color(nsColor: .windowBackgroundColor) : .black)
                .shadow(color: .black.opacity(intensity * 0.24), radius: 8, y: 4)
                .overlay {
                    shape.stroke(edge.opacity(0.085 * intensity), lineWidth: 3)
                        .mask(shape)
                        .mask {
                            Rectangle().frame(height: 5)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .padding(.top, barHeight)
                        }
                }
                .overlay {
                    shape.stroke(edge.opacity(contrast == .increased ? 0.85 : 0.22),
                                 lineWidth: contrast == .increased ? 2 : 1 / scale)
                        .mask { Rectangle().padding(.top, barHeight) }
                        .opacity(intensity)
                }
                .overlay {
                    if motion == .ripple {
                        Circle()
                            .stroke(edge.opacity(frame.ringOpacity), lineWidth: 4)
                            .frame(width: 2 * frame.ringRadius, height: 2 * frame.ringRadius)
                            .blur(radius: 3)
                            .position(x: anchorX, y: barHeight)
                            .mask(shape)
                    }
                }
                .opacity(frame.opacity)
        }
    }
}
