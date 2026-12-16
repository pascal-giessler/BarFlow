import CoreGraphics
import ItemEngine
import ItemIdentity
import ItemImages
import Testing
@testable import Shelf

private func item(_ name: String) -> MenuBarItem {
    MenuBarItem(key: .app(name), appName: name, title: nil, frame: .zero, zone: .visible)
}

private func glyph(white: CGFloat) -> CGImage {
    let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: white, alpha: 1))
    context.fill(CGRect(x: 2, y: 2, width: 4, height: 4))  // a glyph on a transparent tile
    return context.makeImage()!
}

@Suite struct ItemControlTests {
    private let a = item("A"), b = item("B"), c = item("C")
    private let clock = MenuBarItem(key: .system("com.apple.menuextra.clock"), appName: "Clock", title: nil,
                                    frame: .zero, zone: .visible)

    /// Captured Menu bar glyphs are white or black on transparency. A tile shaded against the
    /// glyph keeps both readable on the translucent Island.
    @Test func tilesAreShadedAgainstTheGlyph() {
        #expect(GlyphTone(glyph(white: 1)) == .light)
        #expect(GlyphTone(glyph(white: 0)) == .dark)
        #expect(GlyphTone(glyph(white: 1)).tile != GlyphTone(glyph(white: 0)).tile)
    }

    /// App icons are full colour and readable on any tile, so they all share the dark one; only
    /// captured glyphs are shaded per image (on-device check: mixed tiles looked uneven).
    @Test func appIconsShareOneTileAndCapturesAreShadedPerImage() {
        #expect(GlyphTone(ItemImage(image: glyph(white: 0), source: .appIcon)) == .light)
        #expect(GlyphTone(ItemImage(image: glyph(white: 0), source: .capture)) == .dark)
    }

    /// Right-click offers the other two places. Joining the Menu bar lands before the fixed items.
    @Test func quickMovesOfferTheOtherPlaces() {
        let rows = EditorItems(menuBar: [a, clock], shelf: [b], hidden: [c])
        let moves = rows.quickMoves(for: b.key)
        #expect(moves.map(\.placement) == [.menuBar, .hidden])
        #expect(moves.first?.index == 1)
        #expect(rows.quickMoves(for: a.key).map(\.placement) == [.shelf, .hidden])
        #expect(rows.quickMoves(for: clock.key).isEmpty)
    }
}

extension ItemControlTests {
    @Test func descriptionsDistinguishLocationAndMoveRestrictions() {
        #expect(clock.shelfDescription(place: .menuBar, doesntFit: false, missing: false)
                == "Clock — Menu bar — Must stay in the Menu bar")
        #expect(a.shelfDescription(place: .hidden, doesntFit: false, missing: true) == "A — Hidden — Not on this Mac")
        #expect(b.shelfDescription(place: .shelf, doesntFit: true, missing: false)
                == "B — Shelf — Doesn’t fit in the Menu bar")
        #expect(c.shelfDescription(place: nil, doesntFit: false, missing: false) == "C")
    }
}
