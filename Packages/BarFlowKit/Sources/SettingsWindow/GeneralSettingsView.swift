import AppShell
import BartopStore
import SwiftUI

struct GeneralSettingsView: View {
    let model: GeneralSettingsModel
    let snapshot: BartopSnapshot
    let perform: PerformSettingsAction

    var body: some View {
        let prefs = ShelfPreferences(settings: snapshot.settings)
        let reveal = RevealPreferences(settings: snapshot.settings)
        let bindings = HotkeySettings(settings: snapshot.settings)
        Form {
            Section {
                Toggle("Launch BarFlow at login", isOn: Binding(
                    get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                    set: { value in perform { try await model.setLogin(value) } }))
                    .disabled(model.changingLogin)
            } header: {
                Text("Startup")
            } footer: {
                if model.loginStatus == .requiresApproval {
                    Text("Allow BarFlow in System Settings → General → Login Items & Extensions.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Show BarFlow in the Menu bar", isOn: Binding(get: { reveal.showsOwnIcon }, set: { value in
                    perform { try await model.environment.store.setOwnIconVisible(value) }
                }))
                Picker("When a watched item changes", selection: Binding(get: { reveal.mode }, set: { value in
                    perform { try await model.environment.store.setRevealMode(value) }
                })) {
                    Text("Badge and glow").tag(WatchedItemReveal.badgeAndGlow)
                    Text("Peek").tag(WatchedItemReveal.peek)
                }
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Control-click an item on the Shelf to watch it. Peek briefly shows the changed item below the Menu bar.")
            }
            .disabled(snapshot.fileStatus != .writable)
            Section("Shelf") {
                Picker("Open the Shelf", selection: Binding(get: { prefs.opening }, set: { value in
                    perform { try await model.setPreference(.opening(value)) }
                })) {
                    ForEach(ShelfOpening.allCases, id: \.self) { Text($0.title) }
                }
                Toggle("Pin the Shelf", isOn: Binding(get: { prefs.isPinned }, set: { value in
                    perform { try await model.setPreference(.pinned(value)) }
                }))
                Toggle("Keep the Shelf visible while a menu is open",
                       isOn: Binding(get: { prefs.staysVisibleWhileMenuOpen }, set: { value in
                    perform { try await model.setPreference(.staysVisibleWhileMenuOpen(value)) }
                }))
            }
            .disabled(snapshot.fileStatus != .writable)
            Section {
                recorder("Shelf shortcut", kind: .shelf, value: bindings.shelfShortcut.displayName)
                recorder("Bartop switcher modifiers", kind: .switcher, value: bindings.switcherModifiers.symbols)
                if !model.conflicts.isEmpty {
                    ForEach(model.conflicts, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    Button("Retry shortcuts") { model.updateBindings(bindings, retry: true) }
                }
            } header: {
                Text("Keyboard shortcuts")
            } footer: {
                Text("Hold \(bindings.switcherModifiers.symbols) and press ← or → to choose a Bartop. Release to switch.")
            }
        }
        .toggleStyle(.switch)
        .onAppear { model.refreshLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLogin()
        }
    }

    private func recorder(_ title: String, kind: ShortcutCapture.Kind, value: String) -> some View {
        LabeledContent(title) {
            ShortcutRecorder(kind: kind, value: value, record: { change in
                perform { try await model.setShortcut(change) }
            }, recordingChanged: model.setRecording)
            .fixedSize()
            .disabled(snapshot.fileStatus != .writable)
        }
    }
}
