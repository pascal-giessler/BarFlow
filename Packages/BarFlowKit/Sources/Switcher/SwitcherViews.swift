import Accessibility
import AppKit
import BartopStore
import ItemIdentity
import SwiftUI

struct SwitcherMotion {
    let reduceMotion: Bool

    var selectionStretch: CGFloat { reduceMotion ? 0 : 0.26 }

    func surfaceStretch(width: CGFloat) -> CGFloat {
        // Leave three points of clearance inside the panel's transparent margin.
        reduceMotion || width <= 0 ? 0 : min(0.022, 9 / width)
    }

    func fixedEdge(from previous: Int, to next: Int) -> UnitPoint {
        next > previous ? .leading : .trailing
    }
}

struct SwitcherLayout {
    static let gap: CGFloat = 8
    static let inset: CGFloat = 16
    let cardWidth: CGFloat
    let width: CGFloat

    init(count: Int, maximumWidth: CGFloat) {
        let available = max(0, maximumWidth - 2 * Self.inset)
        cardWidth = min(152, available)
        let row = CGFloat(count) * cardWidth + CGFloat(max(0, count - 1)) * Self.gap
        width = min(maximumWidth, row + 2 * Self.inset)
    }
}

extension Bartop {
    /// Bartops share the Menu bar row, so a card previews what sets it apart: its Shelf.
    var previewKeys: ArraySlice<ItemKey> {
        shelf.prefix(shelf.count > 6 ? 4 : 6)
    }

    var shelfSummary: String {
        switch shelf.count {
        case 0: "Empty Shelf"
        case 1: "1 Shelf item"
        default: "\(shelf.count) Shelf items"
        }
    }
}

struct SwitcherCards: View {
    let bartops: [Bartop]
    let highlightedIndex: Int
    let itemImages: [ItemKey: CGImage]
    let maximumWidth: CGFloat
    let select: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction
    @State private var fixedEdge: UnitPoint = .leading

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    @State private var hovered: UUID?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        let motion = SwitcherMotion(reduceMotion: reduceMotion)
        let layout = SwitcherLayout(count: bartops.count, maximumWidth: maximumWidth)
        let cardWidth = layout.cardWidth
        let width = layout.width
        let gap = SwitcherLayout.gap
        let inset = SwitcherLayout.inset
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: gap) {
                    ForEach(Array(bartops.enumerated()), id: \.element.id) { index, bartop in
                        Button { select(bartop.id) } label: {
                            BartopCard(bartop: bartop, itemImages: itemImages,
                                       highlighted: highlightedIndex == index, hovered: hovered == bartop.id)
                                .frame(width: cardWidth)
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hovered = bartop.id }
                            else if hovered == bartop.id { hovered = nil }
                        }
                        .help(bartop.name)
                        .accessibilityLabel(bartop.name)
                        .accessibilityValue("\(index + 1) of \(bartops.count), \(bartop.shelfSummary)")
                        .accessibilityHint("Switch to this Bartop")
                        .accessibilityAddTraits(highlightedIndex == index ? .isSelected : [])
                        .id(bartop.id)
                    }
                }
                .background(alignment: .leading) {
                    if !reduceMotion {
                        SelectionPill()
                            .frame(width: cardWidth)
                            .modifier(SwitcherStretch(index: highlightedIndex, amount: motion.selectionStretch, anchor: .center))
                            .offset(x: CGFloat(highlightedIndex) * (cardWidth + gap) *
                                    (direction == .rightToLeft ? -1 : 1))
                            .animation(.snappy(duration: 0.26), value: highlightedIndex)
                            .allowsHitTesting(false)
                    }
                }
                .padding(inset)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .frame(width: width, height: BartopCard.height + 2 * inset)
            .onChange(of: highlightedIndex, initial: true) { previous, next in
                if voiceOver { AccessibilityNotification.Announcement(bartops[next].name).post() }
                fixedEdge = motion.fixedEdge(from: previous, to: next)
                withAnimation(reduceMotion || previous == next ? nil : .smooth(duration: 0.26)) {
                    reader.scrollTo(bartops[next].id, anchor: .center)
                }
            }
        }
        .clipShape(shape)
        .background {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                Color.clear.glassEffect(.regular, in: shape)
            }
        }
        .overlay {
            if contrast == .increased || reduceTransparency {
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.8 : 0.35),
                                   lineWidth: contrast == .increased ? 2 : 1 / scale)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(reduceTransparency ? 0.16 : 0), radius: 5, y: 2)
        .modifier(SwitcherStretch(index: reduceMotion ? 0 : highlightedIndex, amount: motion.surfaceStretch(width: width),
                                  anchor: fixedEdge))
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bartop switcher")
    }
}

private struct SelectionPill: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        shape.fill(Color.accentColor.opacity(0.14))
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
            .overlay {
                if contrast == .increased { shape.inset(by: 2).strokeBorder(.primary, lineWidth: 1) }
            }
            .accessibilityHidden(true)
    }
}

/// The selection expands around its centre. The surrounding surface stretches
/// only at the travelling edge. Both use render transforms on fixed content.
private struct SwitcherStretch: ViewModifier {
    let index: Int
    let amount: CGFloat
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: index) { view, pulse in
            view.scaleEffect(x: 1 + amount * pulse, y: 1 - amount * pulse * 0.18, anchor: anchor)
        } keyframes: { _ in
            CubicKeyframe(1, duration: 0.075)
            SpringKeyframe(0, duration: 0.22, spring: .init(duration: 0.19, bounce: 0.18))
        }
    }
}

private struct BartopCard: View {
    static let height: CGFloat = 112
    let bartop: Bartop
    let itemImages: [ItemKey: CGImage]
    let highlighted: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: bartop.icon)
                .font(.largeTitle.weight(.medium))
                .symbolRenderingMode(.hierarchical)
                .frame(height: 32)
            Text(bartop.name)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 4) {
                if bartop.shelf.isEmpty {
                    Text(bartop.shelfSummary).font(.caption).lineLimit(1)
                } else {
                    let count = bartop.previewKeys.count
                    ForEach(bartop.previewKeys, id: \.self) { key in
                        if let image = itemImages[key] {
                            Image(decorative: image, scale: 1)
                                .resizable().scaledToFit()
                                .frame(width: 16, height: 16)
                        } else {
                            Text(initial(for: key))
                                .font(.caption2.weight(.semibold))
                                .frame(width: 16, height: 16)
                                .background(.quaternary, in: .rect(cornerRadius: 5, style: .continuous))
                        }
                    }
                    if bartop.shelf.count > count {
                        Text("+\(bartop.shelf.count - count)").font(.caption.monospacedDigit())
                    }
                }
            }
            .frame(height: 16)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background {
            if reduceMotion {
                SelectionPill()
                    .opacity(highlighted ? 1 : 0)
                    .animation(.linear(duration: 0.075), value: highlighted)
            }
        }
        .background(.primary.opacity(hovered && !highlighted ? 0.08 : 0),
                    in: .rect(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if highlighted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.body.weight(.medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .padding(10)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect(cornerRadius: 20, style: .continuous))
        .scaleEffect(highlighted && !reduceMotion ? 1.025 : 1)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: highlighted)
    }

    private func initial(for key: ItemKey) -> String {
        let identifier = switch key.kind {
        case .app(let bundleID, _): bundleID
        case .system(let identifier): identifier
        }
        return identifier.split(separator: ".").last?.prefix(1).uppercased() ?? "?"
    }
}

private struct PillNeck: Shape {
    func path(in rect: CGRect) -> Path {
        let join = rect.maxY - min(9, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 8, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - 8, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - 8, y: join))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY),
                          control: CGPoint(x: rect.maxX - 8, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 8, y: join),
                          control: CGPoint(x: rect.minX + 8, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct BartopNamePill: View {
    let bartop: Bartop
    let maximumWidth: CGFloat
    let barHeight: CGFloat
    let hasNotch: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        let bloom = appeared || reduceMotion
        Label(bartop.name, systemImage: bartop.icon)
            .font(.headline)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(hasNotch ? Color.white : .primary)
            .accessibilityLabel("Bartop, \(bartop.name)")
            .lineLimit(1)
            .opacity(bloom ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12).delay(0.075), value: appeared)
            .padding(.horizontal, 16)
            .frame(maxWidth: maximumWidth)
            .fixedSize(horizontal: true, vertical: true)
            .frame(height: 40)
            .background {
                if hasNotch { Capsule().fill(.black) }
                else if opaque { Capsule().fill(Color(nsColor: .windowBackgroundColor)) }
                else { Color.clear.glassEffect(.regular, in: .capsule) }
            }
            .overlay {
                let edge = hasNotch ? Color.white : .primary
                Capsule().strokeBorder(edge.opacity(contrast == .increased ? 0.8 : 0.24),
                                       lineWidth: contrast == .increased ? 2 : 1 / scale)
            }
            .scaleEffect(x: bloom ? 1 : 0.42, y: bloom ? 1 : 0.15, anchor: .top)
            .offset(y: bloom ? 0 : -barHeight)
            .padding(.top, barHeight)
            .overlay(alignment: .top) {
                if hasNotch {
                    PillNeck().fill(.black)
                        .frame(width: 44, height: barHeight + 2)
                        .scaleEffect(y: bloom ? 1 : 0.45, anchor: .top)
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
            .animation(reduceMotion ? nil : .bouncy(duration: 0.32), value: appeared)
            .onAppear {
                appeared = true
                if voiceOver { AccessibilityNotification.Announcement(bartop.name).post() }
            }
            .ignoresSafeArea()
    }
}
