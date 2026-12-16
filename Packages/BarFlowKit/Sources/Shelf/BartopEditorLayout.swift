import CoreGraphics
import ItemEngine
import ItemIdentity

enum ShelfArrow {
    case left, right, up, down

    func selection(in lines: [[ItemKey]], from selected: ItemKey?) -> ItemKey? {
        let lines = lines.filter { !$0.isEmpty }
        for (row, line) in lines.enumerated() {
            guard let selected, let column = line.firstIndex(of: selected) else { continue }
            switch self {
            case .left:
                if column > 0 { return line[column - 1] }
                return row > 0 ? lines[row - 1].last : selected
            case .right:
                if column + 1 < line.count { return line[column + 1] }
                return row + 1 < lines.count ? lines[row + 1].first : selected
            case .up, .down:
                let next = row + (self == .up ? -1 : 1)
                guard lines.indices.contains(next) else { return selected }
                return lines[next][min(column, lines[next].count - 1)]
            }
        }
        return lines.first?.first
    }
}

public struct EditorItems: Equatable, Sendable {
    private var rows: [Placement: [MenuBarItem]]
    public let doesntFit: Set<ItemKey>
    public let notOnThisMac: Set<ItemKey>

    public init(menuBar: [MenuBarItem], shelf: [MenuBarItem], hidden: [MenuBarItem],
                doesntFit: Set<ItemKey> = [], notOnThisMac: Set<ItemKey> = [], saved: [Placement: [ItemKey]] = [:]) {
        self.notOnThisMac = notOnThisMac
        self.doesntFit = doesntFit
        var seen: Set<ItemKey> = []
        func unique(_ items: [MenuBarItem]) -> [MenuBarItem] { items.filter { seen.insert($0.key).inserted } }
        let fixed = (shelf + hidden).filter(\.isLocked)
        let bar = unique(menuBar.filter { $0.isLocked || !doesntFit.contains($0.key) } + fixed)
        let overflow = (menuBar + shelf + hidden).filter { doesntFit.contains($0.key) }
        let onShelf = unique(overflow + shelf)
        rows = [.menuBar: bar, .shelf: onShelf, .hidden: unique(hidden)]
        insertMissingItems(saved: saved)
    }

    public subscript(_ placement: Placement) -> [MenuBarItem] { rows[placement] ?? [] }

    /// Insert absent apps only into the editor. Running items retain the Arranger’s order,
    /// including overflow on the Shelf and fixed items at the right of the Menu bar.
    private mutating func insertMissingItems(saved: [Placement: [ItemKey]]) {
        guard !notOnThisMac.isEmpty else { return }
        for place in Placement.allCases {
            let order = saved[place] ?? []
            var row = self[place]
            // Without a saved neighbour, start after overflow and before unassigned or fixed items.
            var insertion = row.prefix { doesntFit.contains($0.key) }.count
            for key in order {
                if let index = row.firstIndex(where: { $0.key == key }) {
                    insertion = index + 1
                } else if notOnThisMac.contains(key), let bundleID = key.bundleID {
                    let name = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
                    let item = MenuBarItem(key: key, appName: name, title: nil, frame: .zero,
                                           zone: .offScreen, isRunning: false)
                    row.insert(item, at: insertion)
                    insertion += 1
                }
            }
            rows[place] = row
        }
    }

    public func placement(of key: ItemKey) -> Placement? {
        Placement.allCases.first { self[$0].contains { $0.key == key } }
    }

    /// The other places an item can go in one step, for its context menu. Joining the Menu bar
    /// lands just before the fixed items (Control Centre, Clock); the Shelf and Hidden append.
    func quickMoves(for key: ItemKey) -> [BartopEdit] {
        guard let current = placement(of: key), !key.isLocked else { return [] }
        return Placement.allCases.filter { $0 != current }.compactMap { target in
            let rest = self[target].filter { $0.key != key }
            let index = target == .menuBar ? (rest.firstIndex(where: \.isLocked) ?? rest.count) : rest.count
            return move(key, to: target, at: index)
        }
    }

    /// The callback index is in the displayed destination after taking the moving item out.
    /// Hidden has no order. The marked prefix stays together until the next arrangement arrives.
    func move(_ key: ItemKey, to target: Placement, at index: Int) -> BartopEdit? {
        guard placement(of: key) != nil, !key.isLocked || target == .menuBar else { return nil }
        let rest = self[target].filter { $0.key != key }
        var slot = min(max(0, index), rest.count)
        if target == .shelf {
            let prefix = rest.prefix { doesntFit.contains($0.key) }.count
            slot = doesntFit.contains(key) ? min(slot, prefix) : max(slot, prefix)
        }
        return BartopEdit(key, to: target, at: target == .hidden ? 0 : slot)
    }

    func moving(_ key: ItemKey, with arrow: ShelfArrow) -> BartopEdit? {
        guard let source = placement(of: key), let index = self[source].firstIndex(where: { $0.key == key }),
              let row = Placement.allCases.firstIndex(of: source) else { return nil }
        switch arrow {
        case .left, .right:
            let next = index + (arrow == .left ? -1 : 1)
            guard source != .hidden, self[source].indices.contains(next),
                  let edit = move(key, to: source, at: next), edit.index != index else { return nil }
            return edit
        case .up, .down:
            let next = row + (arrow == .up ? -1 : 1)
            guard Placement.allCases.indices.contains(next) else { return nil }
            return move(key, to: Placement.allCases[next], at: index)
        }
    }

    func preview(_ move: BartopEdit?) -> Self {
        guard let move, let source = placement(of: move.key),
              let index = self[source].firstIndex(where: { $0.key == move.key }) else { return self }
        if source == .hidden && move.placement == .hidden { return self }
        var result = self
        let item = result.rows[source]!.remove(at: index)
        result.rows[move.placement]!.insert(item, at: min(move.index, result[move.placement].count))
        return result
    }
}

/// Use identical geometry when opening directly in Edit Bartop and when drawing its scroll view.
struct IslandEditorLayout {
    static let headerHeight: CGFloat = 32
    let inset: CGFloat
    let width: CGFloat
    let viewportHeight: CGFloat

    init(limit: CGSize, items: EditorItems) {
        inset = min(ShelfLayout.inset, limit.width / 4)
        width = limit.width - 2 * inset
        let available = limit.height - 2 * inset - Self.headerHeight - ShelfLayout.spacing
        viewportHeight = min(EditorGrid(width: width, items: items, original: items).height, max(1, available))
    }

    var panelSize: CGSize {
        let padding = 2 * (inset + ShelfLayout.inset)
        return CGSize(width: width + padding, height: Self.headerHeight + ShelfLayout.spacing + viewportHeight + padding)
    }
}

/// Positions in the editor's local coordinate space, including an empty drop lane in each section.
struct EditorGrid {
    static let cell = ShelfLayout.capsuleSize
    static let gap = ShelfLayout.spacing
    static let heading: CGFloat = 24
    let width: CGFloat
    let columns: Int
    let bounds: [Placement: CGRect]
    let height: CGFloat

    init(width: CGFloat, items: EditorItems, original: EditorItems) {
        self.width = max(1, width)
        columns = max(1, Int((self.width + Self.gap) / (Self.cell.width + Self.gap)))
        var y: CGFloat = 0
        var sections: [Placement: CGRect] = [:]
        for placement in Placement.allCases {
            // Reserve the source lane while previewing a move out of its last wrapped line.
            let count = max(items[placement].count, original[placement].count)
            let lines = max(1, (count + columns - 1) / columns)
            let height = Self.heading + CGFloat(lines) * (Self.cell.height + Self.gap) - Self.gap
            sections[placement] = CGRect(x: 0, y: y, width: self.width, height: height)
            y += height + Self.gap
        }
        bounds = sections
        height = y - Self.gap
    }

    func frame(_ index: Int, in placement: Placement) -> CGRect {
        let x = CGFloat(index % columns) * (Self.cell.width + Self.gap)
        let y = bounds[placement]!.minY + Self.heading + CGFloat(index / columns) * (Self.cell.height + Self.gap)
        return CGRect(x: x, y: y, width: min(width, Self.cell.width), height: Self.cell.height)
    }

    func item(at point: CGPoint, in items: EditorItems) -> ItemKey? {
        for placement in Placement.allCases {
            for (index, item) in items[placement].enumerated() where frame(index, in: placement).contains(point) {
                return item.key
            }
        }
        return nil
    }

    func drop(at point: CGPoint, key: ItemKey, displayed: EditorItems, original: EditorItems) -> BartopEdit? {
        guard let target = Placement.allCases.first(where: { bounds[$0]!.contains(point) }) else { return nil }
        let start = bounds[target]!.minY + Self.heading
        let line = max(0, Int(floor((point.y - start + Self.gap / 2) / (Self.cell.height + Self.gap))))
        let midpoint = frame(0, in: target).midX
        let column = 1 + Int(floor((point.x - midpoint) / (Self.cell.width + Self.gap)))
        let row = displayed[target]
        var slot = min(row.count, line * columns + min(columns, column))
        if let source = row.firstIndex(where: { $0.key == key }), source < slot { slot -= 1 }
        return original.move(key, to: target, at: slot)
    }

    func lines(in items: EditorItems) -> [[ItemKey]] {
        Placement.allCases.flatMap { placement in
            let row = items[placement]
            return stride(from: 0, to: row.count, by: columns).map {
                row[$0..<min(row.count, $0 + columns)].map(\.key)
            }
        }
    }
}

extension EditorGrid {
    /// Preserve identity across rows so a move doesn't reload the image.
    struct Cell: Identifiable {
        let item: MenuBarItem
        let place: Placement
        let index: Int
        let frame: CGRect
        var id: ItemKey { item.key }

        func distance(from other: Cell?) -> Int? {
            guard let other, frame.minY == other.frame.minY else { return nil }
            return index - other.index
        }
    }

    func cells(in items: EditorItems) -> [Cell] {
        Placement.allCases.flatMap { place in
            items[place].enumerated().map { index, item in
                Cell(item: item, place: place, index: index, frame: frame(index, in: place))
            }
        }
    }
}
