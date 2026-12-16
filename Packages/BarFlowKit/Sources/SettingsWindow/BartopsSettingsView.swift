import AppShell
import BartopStore
import SwiftUI

struct BartopsSettingsView: View {
    @Bindable var model: BartopsSettingsModel
    let snapshot: BartopSnapshot
    let perform: PerformSettingsAction
    let arrange: () -> Void
    @Environment(\.displayScale) private var scale

    var body: some View {
        let rows = snapshot.settings.bartops
        let modifiers = HotkeySettings(settings: snapshot.settings).switcherModifiers.symbols
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                LabeledContent("Active Bartop", value: snapshot.activeBartop.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Arrange items…", action: arrange)
            }
            List {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    BartopRow(row: row, active: snapshot.activeBartop.id == row.id,
                              shortcut: index < 9 ? "\(modifiers)\(index + 1)" : nil,
                              canDelete: rows.count > 1,
                              moveUp: index == 0 ? nil : { move(index, to: index - 1, rows: rows) },
                              moveDown: index + 1 == rows.count ? nil : { move(index, to: index + 2, rows: rows) },
                              edit: { change in perform { try await model.edit(row.id, change) } },
                              delete: { model.requestDeletion(row, count: rows.count) })
                }
                .onMove { from, to in perform { try await model.move(from, to: to, in: rows) } }
            }
            .listStyle(.inset)
            .accessibilityLabel("Bartops in switcher order")
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1 / scale)
                    .allowsHitTesting(false)
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("Drag to change the order in the Bartop switcher. A new Bartop copies the active one.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("New Bartop", systemImage: "plus") { perform { try await model.add() } }
            }
        }
        .padding(24)
        .disabled(snapshot.fileStatus != .writable)
        .alert(item: $model.pendingDeletion) { row in
            Alert(title: Text("Delete “\(row.name)”?"), message: Text("This removes the Bartop from your settings."),
                  primaryButton: .destructive(Text("Delete")) { perform { try await model.confirmDeletion(row.id) } },
                  secondaryButton: .cancel())
        }
    }

    private func move(_ from: Int, to destination: Int, rows: [Bartop]) {
        perform { try await model.move(IndexSet(integer: from), to: destination, in: rows) }
    }
}

private struct BartopRow: View {
    let row: Bartop
    let active: Bool
    let shortcut: String?
    let canDelete: Bool
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let edit: (BartopDetailChange) -> Void
    let delete: () -> Void
    @State private var draft: String?
    @FocusState private var editing: Bool

    private let icons = [
        ("Menu bar", "menubar.rectangle"), ("Work", "briefcase.fill"), ("Home", "house.fill"),
        ("Focus", "moon.fill"), ("Travel", "airplane"), ("Play", "gamecontroller.fill"),
        ("Create", "paintpalette.fill"), ("Present", "play.tv.fill"), ("Build", "hammer.fill")
    ]

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Move up", systemImage: "arrow.up") { moveUp?() }.disabled(moveUp == nil)
                Button("Move down", systemImage: "arrow.down") { moveDown?() }.disabled(moveDown == nil)
            } label: {
                Image(systemName: "line.3.horizontal").frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Reorder \(row.name)")
            .accessibilityActions {
                if let moveUp { Button("Move up", action: moveUp) }
                if let moveDown { Button("Move down", action: moveDown) }
            }
            .help("Drag or choose where to move this Bartop")
            Menu {
                ForEach(icons, id: \.1) { title, symbol in
                    Button { edit(.icon(symbol)) } label: { Label(title, systemImage: symbol) }
                }
            } label: { Image(systemName: row.icon).symbolRenderingMode(.hierarchical).frame(width: 24, height: 24) }
            .fixedSize()
            .accessibilityLabel("Icon for \(row.name)")
            TextField("Bartop name", text: Binding(get: { draft ?? row.name }, set: { draft = $0 }))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($editing)
                .onSubmit(commit)
                .onDisappear(perform: commit)
                .onChange(of: editing) { if !editing { commit() } }
                // The saved name arrives asynchronously. Keep showing the draft until it does:
                // clearing it early made the field show the old name, and ending the edit then
                // wrote that old name back over the rename.
                .onChange(of: row.name) { if !editing || draft == row.name { draft = nil } }
                .onExitCommand { draft = nil; editing = false }
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                .opacity(active ? 1 : 0)
                .accessibilityHidden(!active)
                .accessibilityLabel("Active Bartop").help("Active Bartop")
            Text(shortcut ?? "")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 48, alignment: .trailing)
            Button(role: .destructive, action: delete) {
                Image(systemName: "trash").frame(width: 24, height: 24)
            }
            .accessibilityLabel("Delete \(row.name)")
            .buttonStyle(.borderless).disabled(!canDelete)
            .help(canDelete ? "Delete \(row.name)" : "Keep at least one Bartop")
        }
        .padding(.vertical, 8)
    }

    private func commit() {
        guard let draft else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != row.name else {
            self.draft = nil
            return
        }
        // Leave the draft in place; onChange(of: row.name) clears it once the store has the name.
        self.draft = name
        edit(.name(name))
    }
}
