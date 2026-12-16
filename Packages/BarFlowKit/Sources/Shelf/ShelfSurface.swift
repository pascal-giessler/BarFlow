import SwiftUI

/// The notch is solid ink. Only the controls floating above it use glass.
struct ShelfSurface: ViewModifier {
    var radius: CGFloat = 12
    var interactive = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if opaque { shape.fill(Color(nsColor: .controlBackgroundColor)) }
            }
            .glassEffect(opaque ? .identity : interactive ? .regular.interactive() : .regular, in: shape)
            .overlay {
                if contrast == .increased || opaque {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.8 : 0.35),
                                       lineWidth: contrast == .increased ? 1.5 : 1 / scale)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct ShelfFocusRing: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        shape.strokeBorder(.primary, lineWidth: contrast == .increased ? 4 : 3)
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: contrast == .increased ? 3 : 2) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
