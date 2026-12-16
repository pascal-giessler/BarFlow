import Accessibility
import ItemEngine
import ItemIdentity
import ItemImages
import SwiftUI

public struct IslandView: View {
    let content: ShelfContent
    let animation: IslandMotion
    private let currentEditor: () -> IslandEditor?
    var editor: IslandEditor? { currentEditor() }
    let limit: CGSize
    private let hasNotch: Bool
    private let opensInEditor: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var focusedResult: ItemKey?
    @State private var searchFocused = false
    @State private var interaction: IslandInteraction
    private let onEdit: ((ItemKey, Placement, Int) -> Void)?
    let watchActions: ShelfWatchActions
    let peekHovered: (Bool) -> Void
    private let close: () -> Void
    private let imageProvider: any ItemImageProvider
    private let open: (MenuBarItem) -> Void
    private let allow: () -> Void
    private let deferAccessibility: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tiles
    @State private var hovered: ItemKey?
    private var standalone = false
    @State private var appeared = false
    var closing = false

    public init(items: [MenuBarItem], imageProvider: any ItemImageProvider = AppIconProvider(),
                open: @escaping (MenuBarItem) -> Void) {
        self.init(content: .items(EditorItems(menuBar: [], shelf: items, hidden: [])),
                  limit: CGSize(width: ShelfLayout.preferredWidth, height: .greatestFiniteMagnitude),
                  interaction: IslandInteraction(),
                  imageProvider: imageProvider, onEdit: nil, close: {}, open: open,
                  allow: {}, deferAccessibility: {})
        standalone = true
    }

    init(content: ShelfContent, animation: IslandMotion = .liquid, limit: CGSize, interaction: IslandInteraction,
         hasNotch: Bool = false, currentEditor: @escaping () -> IslandEditor? = { nil },
         imageProvider: any ItemImageProvider, onEdit: ((ItemKey, Placement, Int) -> Void)?,
         watchActions: ShelfWatchActions = .init(), peekHovered: @escaping (Bool) -> Void = { _ in },
         close: @escaping () -> Void,
         open: @escaping (MenuBarItem) -> Void, allow: @escaping () -> Void,
         deferAccessibility: @escaping () -> Void) {
        self.animation = animation
        self.hasNotch = hasNotch
        opensInEditor = interaction.isEditing
        self.currentEditor = currentEditor
        self.content = content
        self.limit = limit
        _interaction = State(initialValue: interaction)
        self.onEdit = onEdit
        self.watchActions = watchActions
        self.peekHovered = peekHovered
        self.close = close
        self.imageProvider = imageProvider
        self.open = open
        self.allow = allow
        self.deferAccessibility = deferAccessibility
    }

    var openingSize: CGSize? {
        if case .peek = content {
            return CGSize(width: min(limit.width, ShelfLayout.capsuleSize.width) + 2 * ShelfLayout.inset,
                          height: ShelfLayout.capsuleSize.height + 2 * ShelfLayout.inset)
        }
        guard case .items(let items) = content else { return nil }
        if opensInEditor {
            return IslandEditorLayout(limit: limit, items: editor?.items ?? items).panelSize
        }
        return ShelfLayout(count: items[.shelf].count, limit: limit).browsePanelSize
    }

    public var body: some View {
        let visible = appeared && !closing
        let motion = IslandMotion(reduceMotion: reduceMotion, selected: animation)
        let pace = IslandMotion.openingPace
        ZStack(alignment: .top) {
            switch content {
            case .peek(let item):
                capsule(for: item, peek: true)
                    .modifier(TileHover(distance: hovered == item.key ? 0 : nil))
                    .onHover { hovered = $0 ? item.key : nil }
                    .modifier(TileEntrance(index: 0, visible: visible))
                    .accessibilityLabel(item.shelfName)
                    .accessibilityValue("Changed")
            case .items(let running):
                if interaction.isEditing, let editor {
                    editing(editor.items, onRemove: editor.remove) { key, place, index in
                        editor.move(BartopEdit(key, to: place, at: index))
                    }
                } else if interaction.isEditing, let onEdit {
                    editing(running, onEdit: onEdit)
                } else {
                    browse(editor: running)
                }
            case .accessibility(let count, let viewOnly):
                ViewThatFits(in: .vertical) {
                    permissionCard(count: count, viewOnly: viewOnly).fixedSize(horizontal: false, vertical: true)
                    ScrollView { permissionCard(count: count, viewOnly: viewOnly) }
                }
                .frame(maxHeight: limit.height)
                .frame(width: min(352, limit.width))
                .modifier(ShelfSurface(radius: 16))
            }
        }
        .environment(\.islandMotion, motion)
        .environment(\.colorScheme, hasNotch ? .dark : scheme)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: interaction.isEditing)
        .padding(ShelfLayout.inset)
        .background {
            if standalone { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)) }
        }
        // No shared scale or offset here: it played the same for every motion and hid the tiles'
        // own choreography, which is what tells the motions apart (and what Settings previews).
        .opacity(visible ? 1 : 0)
        .animation(motion == .fade ? .linear(duration: visible ? motion.openingSeconds : motion.closingSeconds).paced(visible ? pace : 1) :
                    visible ? .easeOut(duration: 0.09).delay(motion.itemDelay).paced(pace) : .easeIn(duration: 0.065), value: visible)
        .onAppear { appeared = true }
        .accessibilityHidden(closing)
        .onHover { hovered in
            if case .peek = content { peekHovered(hovered) }
        }
        .onExitCommand(perform: escape)
    }

    private func escape() {
        if !interaction.escape() { close() }
    }

    private func editing(_ editor: EditorItems, onRemove: ((ItemKey) -> Void)? = nil,
                         onEdit: @escaping (ItemKey, Placement, Int) -> Void) -> some View {
        let layout = IslandEditorLayout(limit: limit, items: editor)
        return VStack(alignment: .trailing, spacing: ShelfLayout.spacing) {
            HStack(spacing: 8) {
                Text("Edit Bartop").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("Move with ⌥ and arrow keys").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1)
                Button("Done") { interaction.endEditing() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .frame(minHeight: 24)
            }
            .frame(width: layout.width, height: IslandEditorLayout.headerHeight)
            ScrollViewReader { reader in
                ScrollView {
                    BartopEditorView(items: editor, imageProvider: imageProvider, newItems: interaction.highlights,
                                     watchActions: watchActions, takesFocus: true, reveal: { reader.scrollTo($0) },
                                     tiles: reduceMotion ? nil : tiles, visible: appeared && !closing,
                                     onRemove: onRemove, onOpen: open, onEdit: onEdit)
                        .frame(width: layout.width)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: layout.width, height: layout.viewportHeight)
        }
        .padding(layout.inset)
        .transition(reduceMotion ? .opacity : .offset(y: -14).combined(with: .opacity))
        .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters), phases: .down) { press in
            guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            interaction.endEditing()
            interaction.query = press.characters
            return .handled
        }
    }

    private func browse(editor: EditorItems) -> some View {
        @Bindable var interaction = interaction
        let searching = !interaction.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let results = searching
            ? ShelfSearch.matches(interaction.query, in: editor[.shelf] + editor[.hidden] + editor[.menuBar]) : editor[.shelf]
        let layout = ShelfLayout(count: results.count, limit: limit)
        let selection = results.first(where: { $0.key == interaction.selection }) ?? results.first
        let lines = layout.rows.ranges.map { results[$0].map(\.key) }
        return GlassEffectContainer(spacing: 4) {
            VStack(spacing: ShelfLayout.spacing) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    ShelfSearchField(query: $interaction.query, focused: $searchFocused, navigate: { arrow in
                        interaction.selection = arrow.selection(in: lines, from: selection?.key)
                    }, openSelection: {
                        if let selection { open(selection) }
                    }, escape: escape)
                    .frame(maxWidth: .infinity)
                    if !interaction.query.isEmpty {
                        Button { interaction.query = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24)
                        }
                        .accessibilityLabel("Clear search")
                        .help("Clear search")
                    }
                    Divider().frame(height: 16)
                    Button(action: interaction.beginEditing) {
                        Image(systemName: "pencil").frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Edit Bartop")
                    .help("Edit Bartop")
                    .disabled(self.editor == nil && onEdit == nil)
                }
                .symbolRenderingMode(.hierarchical)
                .buttonStyle(.borderless)
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(width: layout.searchWidth, height: ShelfLayout.capsuleSize.height)
                .modifier(ShelfSurface())
                .overlay {
                    if searchFocused {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                if results.isEmpty {
                    Label(searching ? "No matching items" : "The Shelf is empty",
                          systemImage: searching ? "magnifyingglass" : "rectangle.bottomthird.inset.filled")
                        .font(.callout)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .frame(width: layout.searchWidth, height: ShelfLayout.capsuleSize.height)
                } else {
                    buttons(for: results, editor: editor, layout: layout, searching: searching, selection: selection?.key)
                    if searching, let selection, let place = editor.placement(of: selection.key) {
                        HStack(spacing: 8) {
                            Text(selection.shelfName).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Label(place.shelfLabel, systemImage: place.shelfSymbol)
                                .foregroundStyle(.secondary).fixedSize()
                        }
                        .font(.callout)
                        .lineLimit(1)
                        .frame(width: max(1, layout.searchWidth - 16), height: ShelfLayout.resultCaptionHeight)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .onChange(of: focusedResult) { _, key in
            if let key { interaction.selection = key }
        }
        .onChange(of: selection?.key) { _, key in
            guard voiceOver, searchFocused else { return }
            if let selection, let key {
                let name = selection.shelfDescription(place: editor.placement(of: key),
                                                      doesntFit: editor.doesntFit.contains(key), missing: false)
                AccessibilityNotification.Announcement(name).post()
            } else if searching {
                AccessibilityNotification.Announcement("No matching items").post()
            }
        }
    }

    @ViewBuilder private func buttons(for items: [MenuBarItem], editor: EditorItems, layout: ShelfLayout,
                                      searching: Bool, selection: ItemKey?) -> some View {
        let doesntFit = editor.doesntFit
        let commit = onEdit.map { onEdit in { (move: BartopEdit) in onEdit(move.key, move.placement, move.index) } }
        let spacing = ShelfLayout.spacing
        let rows = ForEach(layout.rows.ranges, id: \.lowerBound) { range in
            let focus = hovered.flatMap { key in items[range].firstIndex { $0.key == key } }
            HStack(spacing: spacing) {
                ForEach(Array(items[range].enumerated()), id: \.element.key) { column, item in
                    let index = range.lowerBound + column
                    capsule(for: item)
                        .focused($focusedResult, equals: item.key)
                        .overlay {
                            if selection == item.key {
                                ShelfFocusRing()
                            }
                        }
                        .shelfItemDetails(item, place: editor.placement(of: item.key), doesntFit: doesntFit.contains(item.key),
                                         isNew: interaction.highlights.contains(item.key), actions: watchActions)
                        .accessibilityAddTraits(selection == item.key ? .isSelected : [])
                        .itemMenu(for: item.key, moves: editor.quickMoves(for: item.key), commit: commit,
                                  actions: watchActions)
                        .modifier(TileHover(distance: focus.map { index - $0 }))
                        .onHover { inside in
                            if inside { hovered = item.key }
                            else if hovered == item.key { hovered = nil }
                        }
                        .modifier(TileEntrance(index: column, count: range.count, visible: appeared && !closing))
                        .tilePosition(item.key, in: reduceMotion ? nil : tiles)
                        .id(item.key)
                }
            }
            .id(range.lowerBound)
        }
        let available = layout.availableRowsHeight(searching: searching)
        if layout.rowsHeight > available {
            ScrollViewReader { reader in
                ScrollView(.vertical) { LazyVStack(spacing: spacing) { rows } }
                    .onChange(of: selection) { _, key in
                        guard let index = items.firstIndex(where: { $0.key == key }),
                              let row = layout.rows.ranges.first(where: { $0.contains(index) }) else { return }
                        reader.scrollTo(row.lowerBound)
                    }
            }
            .frame(width: layout.rows.width, height: available)
        } else {
            VStack(spacing: spacing) { rows }
        }
    }

    private func capsule(for item: MenuBarItem, peek: Bool = false) -> some View {
        Button { open(item) } label: {
            ShelfArtwork(item: item, imageProvider: imageProvider, highlighted: peek || interaction.highlights.contains(item.key))
                .frame(width: min(ShelfLayout.capsuleSize.width, limit.width), height: ShelfLayout.capsuleSize.height)
                .contentShape(.rect(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TilePress())
    }

    private func permissionCard(count: Int, viewOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(ShelfPermission.title(count: count), systemImage: "menubar.rectangle")
                .font(.headline)
                .symbolRenderingMode(.hierarchical)
                .accessibilityAddTraits(.isHeader)
            Text(viewOnly
                 ? "To open and arrange Menu bar items, turn on BarFlow in System Settings under Privacy & Security → Accessibility."
                 : "Allow Accessibility so BarFlow can show, open and arrange your Menu bar items.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !viewOnly {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Not now", action: deferAccessibility)
                    Button("Allow Accessibility…", action: allow)
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding(.top, 8)
            } else {
                Button("Allow Accessibility…", action: allow)
                    .controlSize(.large)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

enum ShelfPermission {
    static func title(count: Int) -> String {
        switch count {
        case ...0: "Set up your Shelf"
        case 1: "1 item is behind the notch"
        default: "\(count) items are behind the notch"
        }
    }
}
