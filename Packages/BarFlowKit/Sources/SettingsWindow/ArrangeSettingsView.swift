import ItemIdentity
import SwiftUI

/// The host supplies the shared editor and artwork from the same arrangement as the preview.
@MainActor
public struct ArrangeSettingsContent {
    public struct Item: Identifiable {
        public let id: ItemKey
        let name: String
        let image: () async -> CGImage?

        public init(key: ItemKey, name: String, image: @escaping () async -> CGImage?) {
            id = key
            self.name = name
            self.image = image
        }
    }

    public typealias Move = (ItemKey, Placement, Int) -> Void
    public typealias Remove = (ItemKey) -> Void

    let fitting: [Item]
    let overflow: [Item]
    package let move: (ItemKey, Placement, Int) async throws -> Void
    package let remove: (ItemKey) async throws -> Void
    let editor: (@escaping Move, @escaping Remove) -> AnyView

    public init<Editor: View>(menuBar: [Item], shelf: [Item], doesntFit: Set<ItemKey>,
                              move: @escaping (ItemKey, Placement, Int) async throws -> Void,
                              remove: @escaping (ItemKey) async throws -> Void,
                              editor: @escaping (@escaping Move, @escaping Remove) -> Editor) {
        fitting = menuBar.filter { !doesntFit.contains($0.id) }
        overflow = (menuBar + shelf).filter { doesntFit.contains($0.id) }
        self.move = move
        self.remove = remove
        self.editor = { AnyView(editor($0, $1)) }
    }
}

struct ArrangeSettingsView: View {
    let name: String
    let content: ArrangeSettingsContent?
    let perform: PerformSettingsAction

    var body: some View {
        Form {
            if let content {
                Section {
                    MenuBarReplica(content: content)
                        .padding(.vertical, 8)
                } header: {
                    Text("Menu bar preview")
                } footer: {
                    if !content.overflow.isEmpty {
                        Text("Items to the left of the notch don’t fit in the Menu bar. They appear first on the Shelf.")
                    }
                }
                Section {
                    content.editor({ key, placement, index in
                        perform { try await content.move(key, placement, index) }
                    }, { key in
                        perform { try await content.remove(key) }
                    })
                    .padding(.vertical, 8)
                } header: {
                    Text("Active Bartop — \(name)")
                } footer: {
                    Text("Drag items or use Option and the arrow keys to move them. You can still find Hidden items by searching the Shelf.")
                }
            } else {
                ContentUnavailableView("Can’t read the Menu bar", systemImage: "menubar.rectangle",
                                       description: Text("Check that BarFlow is allowed in System Settings under Privacy & Security → Accessibility."))
            }
        }
    }
}

private struct MenuBarReplica: View {
    let content: ArrangeSettingsContent
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.displayScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            items(content.overflow, overflow: true)
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                .fill(.black)
                .frame(width: 46, height: 17)
                .accessibilityHidden(true)
            items(content.fitting, overflow: false)
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            if opaque { shape.fill(Color(nsColor: .windowBackgroundColor)) }
            else { shape.fill(.regularMaterial) }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1 / scale)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu bar preview")
    }

    private func items(_ items: [ArrangeSettingsContent.Item], overflow: Bool) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(items) { item in ReplicaIcon(item: item, overflow: overflow) }
            }
            .padding(.horizontal, 8)
        }
        .defaultScrollAnchor(.trailing)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
    }
}

private struct ReplicaIcon: View {
    let item: ArrangeSettingsContent.Item
    let overflow: Bool
    @State private var image: CGImage?

    var body: some View {
        let label = overflow ? "\(item.name) — Doesn’t fit in the Menu bar" : item.name
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Text(item.name.prefix(1).uppercased()).font(.caption.weight(.medium))
            }
        }
        .frame(width: 16, height: 16)
        .shadow(color: .primary.opacity(0.65), radius: 1)
        .padding(4)
        .background(.quaternary, in: .rect(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if overflow {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.primary, Color(nsColor: .windowBackgroundColor))
            }
        }
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .task(id: item.id) {
            let loaded = await item.image()
            if !Task.isCancelled { image = loaded }
        }
    }
}
