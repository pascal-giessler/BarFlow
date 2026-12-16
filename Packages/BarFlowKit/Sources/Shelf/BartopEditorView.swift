import ItemEngine
import ItemIdentity
import ItemImages
import SwiftUI

extension Placement {
    var shelfSymbol: String {
        switch self {
        case .menuBar: "menubar.rectangle"
        case .shelf: "rectangle.bottomthird.inset.filled"
        case .hidden: "eye.slash"
        }
    }

    var shelfLabel: String {
        switch self {
        case .menuBar: "Menu bar"
        case .shelf: "Shelf"
        case .hidden: "Hidden"
        }
    }
}

extension ShelfArrow {
    init?(_ key: KeyEquivalent) {
        switch key {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .up
        case .downArrow: self = .down
        default: return nil
        }
    }
}

/// A controlled editor for a Bartop. Supply the updated lists after each edit.
/// Indices are zero-based in the destination with the moving item removed. Hidden ignores the index.
public struct BartopEditorView: View {
    private let items: EditorItems
    private let imageProvider: any ItemImageProvider
    private let newItems: Set<ItemKey>
    private let onRemove: ((ItemKey) -> Void)?
    private let onEdit: (ItemKey, Placement, Int) -> Void
    private let onOpen: ((MenuBarItem) -> Void)?
    private let watchActions: ShelfWatchActions
    private let takesFocus: Bool
    private var showsShelfBackground = false
    @Environment(\.displayScale) private var scale
    private let tiles: Namespace.ID?
    private let visible: Bool
    @State private var hovered: ItemKey?
    private let reveal: (ItemKey) -> Void

    @State private var width = ShelfLayout.preferredWidth
    @State private var dragged: ItemKey?
    @State private var preview: BartopEdit?
    @GestureState private var dragging = false
    @FocusState private var selected: ItemKey?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(menuBar: [MenuBarItem], shelf: [MenuBarItem], hidden: [MenuBarItem],
                imageProvider: any ItemImageProvider = AppIconProvider(), doesntFit: Set<ItemKey> = [],
                newItems: Set<ItemKey> = [], notOnThisMac: Set<ItemKey> = [],
                onRemove: ((ItemKey) -> Void)? = nil, onOpen: ((MenuBarItem) -> Void)? = nil,
                onEdit: @escaping (ItemKey, Placement, Int) -> Void) {
        self.init(items: EditorItems(menuBar: menuBar, shelf: shelf, hidden: hidden, doesntFit: doesntFit, notOnThisMac: notOnThisMac),
                  imageProvider: imageProvider, newItems: newItems, takesFocus: false, reveal: { _ in },
                  onRemove: onRemove, onOpen: onOpen, onEdit: onEdit)
    }

    public init(items: EditorItems, imageProvider: any ItemImageProvider = AppIconProvider(),
                newItems: Set<ItemKey> = [], onRemove: @escaping (ItemKey) -> Void,
                onEdit: @escaping (ItemKey, Placement, Int) -> Void) {
        self.init(items: items, imageProvider: imageProvider, newItems: newItems, takesFocus: false,
                  reveal: { _ in }, onRemove: onRemove, onOpen: nil, onEdit: onEdit)
    }

    init(items: EditorItems, imageProvider: any ItemImageProvider, newItems: Set<ItemKey>,
         watchActions: ShelfWatchActions = .init(), takesFocus: Bool, reveal: @escaping (ItemKey) -> Void,
         tiles: Namespace.ID? = nil, visible: Bool = true,
         onRemove: ((ItemKey) -> Void)? = nil, onOpen: ((MenuBarItem) -> Void)?,
         onEdit: @escaping (ItemKey, Placement, Int) -> Void) {
        self.tiles = tiles
        self.visible = visible
        self.items = items
        self.imageProvider = imageProvider
        self.newItems = newItems
        self.watchActions = watchActions
        self.takesFocus = takesFocus
        self.reveal = reveal
        self.onOpen = onOpen
        self.onRemove = onRemove
        self.onEdit = onEdit
    }

    /// Settings uses the same preview grid for the Shelf background, including during drags.
    package func islandShelfBackground(for _: EditorItems) -> Self {
        var copy = self
        copy.showsShelfBackground = true
        return copy
    }

    public var body: some View {
        GlassEffectContainer(spacing: 4) {
            editor
        }
    }

    private var editor: some View {
        let displayed = items.preview(preview)
        let grid = EditorGrid(width: width, items: displayed, original: items)
        let lines = grid.lines(in: items)
        let selection = selected.flatMap { items.placement(of: $0) == nil ? nil : $0 } ?? lines.first?.first
        let cells = grid.cells(in: displayed)
        let focus = cells.first { $0.item.key == hovered && dragged == nil }
        let spring: Animation? = reduceMotion ? nil : .snappy(duration: 0.26)
        return ZStack(alignment: .topLeading) {
            ForEach(Placement.allCases, id: \.self) { place in
                let bounds = grid.bounds[place]!
                let destination = preview?.placement == place
                let shelf = showsShelfBackground && place == .shelf
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                if shelf || place == .hidden || destination {
                    shape.fill(shelf ? Color(nsColor: .windowBackgroundColor) : .primary.opacity(0.055))
                        .overlay {
                            if destination {
                                shape.strokeBorder(Color.accentColor, lineWidth: 2)
                            } else if shelf {
                                shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1 / scale)
                            }
                        }
                        .frame(width: bounds.width + 8, height: bounds.height + 8)
                        .offset(x: -4, y: bounds.minY - 4)
                        .animation(spring, value: bounds)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                Label(place.shelfLabel, systemImage: place.shelfSymbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(place == .hidden ? .secondary : .primary)
                    .padding(.leading, 8)
                    .accessibilityAddTraits(.isHeader)
                    .frame(height: EditorGrid.heading)
                    .offset(y: bounds.minY)
                    .animation(spring, value: bounds.minY)
                if displayed[place].isEmpty {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .overlay {
                            Text("Drop items here").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: width, height: EditorGrid.cell.height)
                        .offset(y: grid.frame(0, in: place).minY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(place.shelfLabel) is empty")
                }
            }
            // Two slower echoes of the destination follow the moving tile.
            // Their offsets animate independently of the grid and drop targets.
            if !reduceMotion, let moving = cells.first(where: { $0.item.key == dragged }) {
                ForEach(1...2, id: \.self) { step in
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.primary.opacity(0.10 / Double(step)))
                        .frame(width: moving.frame.width, height: moving.frame.height)
                        .scaleEffect(1 - 0.09 * CGFloat(step))
                        .offset(x: moving.frame.minX, y: moving.frame.minY)
                        .animation(.smooth(duration: 0.26 + Double(step) * 0.08), value: moving.frame)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            ForEach(cells) { slot in
                let frame = slot.frame
                let item = slot.item
                let moving = dragged == item.key
                cell(item, in: slot.place, frame: frame, selected: selected == item.key)
                    .modifier(TileHover(distance: slot.distance(from: focus)))
                    .onHover { inside in
                        if inside { hovered = item.key }
                        else if hovered == item.key { hovered = nil }
                    }
                    .modifier(TileEntrance(index: slot.index, visible: visible))
                    .scaleEffect(moving && !reduceMotion ? 1.07 : 1)
                    .animation(spring, value: moving)
                    .tilePosition(item.key, in: tiles)
                    .offset(x: frame.minX, y: frame.minY)
                    .id(item.key)
                    .animation(spring, value: frame)
                    .zIndex(moving ? 1 : 0)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: grid.height, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max(1, $0) }
        .contentShape(Rectangle())
        .simultaneousGesture(drag)
        .onChange(of: dragging) { _, active in if !active { clearDrag() } }
        .onChange(of: items) {
            if let move = preview { preview = items.move(move.key, to: move.placement, at: move.index) }
            if !dragging, let selected {
                if items.placement(of: selected) == nil { self.selected = selection }
                else { reveal(selected) }
            }
        }
        .onChange(of: selected) { _, key in
            if !dragging, let key { reveal(key) }
        }
        .onAppear { if takesFocus { selected = selection } }
        .onKeyPress(phases: [.down, .repeat]) { press in
            let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
            if let arrow = ShelfArrow(press.key) {
                if modifiers == .option, let current = selection {
                    if let move = items.moving(current, with: arrow) { commit(move) }
                } else if modifiers.isEmpty {
                    selected = arrow.selection(in: lines, from: selection)
                } else { return .ignored }
                return .handled
            }
            if press.key == "w", press.phase == .down, modifiers == .option,
               let current = selection, let toggle = watchActions.toggle, !items.notOnThisMac.contains(current) {
                toggle(current)
                return .handled
            }
            if press.key == .delete, press.phase == .down, modifiers.isEmpty,
               let current = selection, items.notOnThisMac.contains(current), let onRemove {
                onRemove(current)
                return .handled
            }
            if press.key == .return, modifiers.isEmpty, let current = selection, let place = items.placement(of: current),
               !items.notOnThisMac.contains(current), let item = items[place].first(where: { $0.key == current }), let onOpen {
                onOpen(item)
                return .handled
            }
            return .ignored
        }
    }

    private func cell(_ item: MenuBarItem, in place: Placement, frame: CGRect, selected isSelected: Bool) -> some View {
        let marked = place == .shelf && items.doesntFit.contains(item.key)
        let missing = items.notOnThisMac.contains(item.key)
        return ShelfArtwork(item: item, imageProvider: missing ? AppIconProvider() : imageProvider,
                            highlighted: newItems.contains(item.key),
                            glyphOpacity: missing ? 0.45 : (place == .hidden ? 0.78 : 1))
            .frame(width: frame.width, height: frame.height)
            .overlay {
                if isSelected { ShelfFocusRing() }
            }
            .overlay(alignment: .leading) {
                if preview?.key == item.key {
                    Capsule().fill(Color.accentColor).frame(width: 3).offset(x: -3)
                }
            }
            .contentShape(.rect(cornerRadius: 12, style: .continuous))
            .focusable()
            .focused($selected, equals: item.key)
            .focusEffectDisabled()
            .onTapGesture { selected = item.key }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Use Option and the arrow keys to move this item.")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction {
                selected = item.key
                if !missing { onOpen?(item) }
            }
            .shelfItemDetails(item, place: place, doesntFit: marked, isNew: newItems.contains(item.key),
                              missing: missing, actions: watchActions)
            .itemMenu(for: item.key, moves: items.quickMoves(for: item.key), commit: { commit($0) },
                      actions: missing ? .init() : watchActions,
                      left: items.moving(item.key, with: .left), right: items.moving(item.key, with: .right),
                      remove: missing ? onRemove : nil)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if dragged == nil {
                    let grid = EditorGrid(width: width, items: items, original: items)
                    dragged = grid.item(at: value.startLocation, in: items)
                    if let dragged { selected = dragged }
                }
                guard let dragged else { return }
                preview = drop(at: value.location, key: dragged)
            }
            .onEnded { value in
                if let dragged, let move = drop(at: value.location, key: dragged) {
                    commit(move)
                }
                clearDrag()
            }
    }

    private func drop(at point: CGPoint, key: ItemKey) -> BartopEdit? {
        let displayed = items.preview(preview)
        let grid = EditorGrid(width: width, items: displayed, original: items)
        return grid.drop(at: point, key: key, displayed: displayed, original: items)
    }

    private func clearDrag() {
        dragged = nil
        preview = nil
    }

    private func commit(_ move: BartopEdit) {
        selected = move.key
        onEdit(move.key, move.placement, move.index)
    }
}
