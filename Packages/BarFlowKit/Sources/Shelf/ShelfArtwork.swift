import ItemEngine
import ItemIdentity
import ItemImages
import SwiftUI

extension MenuBarItem {
    var shelfName: String {
        guard let title, !title.isEmpty, title != appName else { return appName }
        return "\(appName) — \(title)"
    }
}

/// Whether a captured glyph is light or dark. Menu bar glyphs are white or black on
/// transparency, so on the Island they need a tile shaded against them.
enum GlyphTone: Equatable {
    case light, dark

    /// Alpha-weighted mean luminance of the image, sampled at 8×8.
    init(_ image: CGImage) {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        var luminance = 0.0, coverage = 0.0
        if drawn {
            for pixel in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[pixel + 3]) / 255
                guard alpha > 0 else { continue }
                // Premultiplied: divide the colour back out before weighting by coverage.
                let r = Double(pixels[pixel]) / 255 / alpha, g = Double(pixels[pixel + 1]) / 255 / alpha
                let b = Double(pixels[pixel + 2]) / 255 / alpha
                luminance += (0.2126 * r + 0.7152 * g + 0.0722 * b) * alpha
                coverage += alpha
            }
        }
        self = coverage > 0 && luminance / coverage < 0.5 ? .dark : .light
    }

    /// Only captured glyphs need an opposing tone. App icons keep the same glass.
    init(_ artwork: ItemImage) {
        self = artwork.source == .appIcon ? .light : GlyphTone(artwork.image)
    }

    var tile: Color { self == .light ? .black : .white }
}

private struct RevealRim: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swept = false

    var body: some View {
        let accent = Color.accentColor
        AngularGradient(colors: [accent, accent, .white, accent, accent], center: .center)
            .scaleEffect(2)
            .rotationEffect(.degrees(swept && !reduceMotion ? 720 : 0))
            .mask { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(lineWidth: 1.75) }
            .shadow(color: accent.opacity(0.45), radius: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .easeInOut(duration: 3.6), value: swept)
            .onAppear { swept = true }
    }
}

struct ShelfArtwork: View {
    let item: MenuBarItem
    let imageProvider: any ItemImageProvider
    var highlighted = false
    var glyphOpacity = 1.0
    @State private var artwork: ItemImage?
    @State private var tone: GlyphTone?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if let artwork {
                Image(decorative: artwork.image, scale: 1).resizable().interpolation(.high).scaledToFit()
            } else {
                Text(item.appName.prefix(1).uppercased())
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        }
        .opacity(glyphOpacity)
        .frame(width: 20, height: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if let tone, artwork?.source == .capture {
                // Keep the glyph legible even when the Menu bar and the window differ.
                let matches = (tone == .light) == (scheme == .dark)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tone.tile.opacity(opaque || contrast == .increased ? 1 : matches ? 0.3 : 0.82))
                    .padding(2)
            }
        }
        .modifier(ShelfSurface(interactive: true))
        .overlay { if highlighted { RevealRim().padding(2) } }
        .task(id: item.key, priority: .utility) {
            guard !Task.isCancelled else { return }
            let image = await imageProvider.image(for: item)
            guard !Task.isCancelled else { return }
            artwork = image
            tone = image.map(GlyphTone.init)
        }
    }
}

struct ShelfWatchActions {
    var watched: Set<ItemKey> = []
    var revealed: Set<ItemKey> = []
    var toggle: ((ItemKey) -> Void)?
}

extension View {
    /// Keep the context menu and VoiceOver actions in sync, including reorder boundaries.
    func itemMenu(for key: ItemKey, moves: [BartopEdit], commit: ((BartopEdit) -> Void)?,
                  actions: ShelfWatchActions, left: BartopEdit? = nil, right: BartopEdit? = nil,
                  remove: ((ItemKey) -> Void)? = nil) -> some View {
        let watched = actions.watched.contains(key)
        let commands = Group {
            if let commit {
                ForEach(moves, id: \.self) { move in
                    Button("Move to \(move.placement.shelfLabel)", systemImage: move.placement.shelfSymbol) { commit(move) }
                }
                if let left { Button("Move left", systemImage: "arrow.left") { commit(left) } }
                if let right { Button("Move right", systemImage: "arrow.right") { commit(right) } }
            }
            if let remove {
                Button("Remove from Bartop", systemImage: "trash", role: .destructive) { remove(key) }
            }
        }
        return overlay {
            if actions.revealed.contains(key) { RevealRim() }
        }
        .contextMenu {
            commands
            if let toggle = actions.toggle {
                if commit != nil && (!moves.isEmpty || left != nil || right != nil) { Divider() }
                Toggle("Watch for changes", isOn: Binding(get: { watched }, set: { _ in toggle(key) }))
                    .help("BarFlow watches this Menu bar item while it sits behind the notch.")
            }
        }
        .accessibilityActions {
            commands
            if let toggle = actions.toggle {
                Button(watched ? "Stop watching" : "Watch for changes") { toggle(key) }
            }
        }
    }

    func shelfItemDetails(_ item: MenuBarItem, place: Placement?, doesntFit: Bool, isNew: Bool,
                          missing: Bool = false, actions: ShelfWatchActions) -> some View {
        let label = item.shelfDescription(place: place, doesntFit: doesntFit, missing: missing)
        let value = [isNew ? "New" : nil, actions.watched.contains(item.key) ? "Watched" : nil,
                     actions.revealed.contains(item.key) ? "Changed" : nil].compactMap { $0 }.joined(separator: ", ")
        return overlay(alignment: .bottomTrailing) {
            if doesntFit || item.isLocked || missing {
                Image(systemName: missing ? "questionmark.circle.fill" : item.isLocked ? "lock.circle.fill" : "arrow.down.circle.fill")
                    .font(.caption)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.primary, Color(nsColor: .windowBackgroundColor))
                    .padding(2)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

extension MenuBarItem {
    func shelfDescription(place: Placement?, doesntFit: Bool, missing: Bool) -> String {
        var parts = [shelfName]
        if let place { parts.append(place.shelfLabel) }
        if missing { parts.append("Not on this Mac") }
        if doesntFit { parts.append("Doesn’t fit in the Menu bar") }
        if isLocked { parts.append("Must stay in the Menu bar") }
        return parts.joined(separator: " — ")
    }
}
