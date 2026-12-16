import AppKit
import AppShell
import BartopStore
import ItemEngine
import ItemImages
import SettingsWindow
import Shelf

@MainActor
protocol SettingsPresenting { func show() }

/// Lets the Settings window reach the coordinator, which exists only after its settings factory.
@MainActor
final class ShelfPreviewHook {
    var show: (@MainActor () -> Void)?
}
extension SettingsWindowController: SettingsPresenting {}

@MainActor
final class CoordinatorSettings: SettingsEnvironment {
    let store: BartopStore
    let loginItem: any LaunchAtLoginControlling = LaunchAtLogin()
    let hotkeyRegistry: HotkeyRegistry
    private let editor: ActiveBartopEditor
    private let images: any ItemImageProvider
    private let catalog: () -> ItemCatalog
    private var spacing: SpacingPreset
    private var sheetObservers: [NSObjectProtocol] = []
    private var relaunchingApps: Task<Void, Never>?
    /// Set once the coordinator exists; it opens the real Shelf.
    var onPreviewShelf: (@MainActor () -> Void)?
    var canPreviewShelf: Bool { onPreviewShelf != nil }
    func previewShelf() { onPreviewShelf?() }

    init(store: BartopStore, registry: HotkeyRegistry, spacing: SpacingPreset, catalog: @escaping () -> ItemCatalog,
         editor: ActiveBartopEditor, images: any ItemImageProvider = AppIconProvider()) {
        self.editor = editor
        self.images = images
        self.store = store
        hotkeyRegistry = registry
        self.spacing = spacing
        self.catalog = catalog
    }

    func arrangeSettings(for bartopID: UUID) -> ArrangeSettingsContent? {
        guard editor.bartopID == bartopID, let items = editor.items else { return nil }
        func icon(_ item: MenuBarItem) -> ArrangeSettingsContent.Item {
            let title = item.title ?? ""
            let name = title.isEmpty || title == item.appName ? item.appName : "\(item.appName) — \(title)"
            return .init(key: item.key, name: name) { [images] in
                await images.image(for: item)?.image
            }
        }
        return ArrangeSettingsContent(menuBar: items[.menuBar].filter(\.isRunning).map(icon),
                                     shelf: items[.shelf].map(icon),
                                     doesntFit: items.doesntFit, move: { [editor] key, placement, index in
            try await editor.move(BartopEdit(key, to: placement, at: index), in: bartopID)
        }, remove: { [editor] key in
            try await editor.remove(key, in: bartopID)
        }, editor: { [images] move, remove in
            BartopEditorView(items: items, imageProvider: images, onRemove: remove, onEdit: move)
                .islandShelfBackground(for: items)
        })
    }

    var openingAnimations: [OpeningAnimationOption] {
        IslandMotion.allCases.map { motion in
            OpeningAnimationOption(id: motion.rawValue, title: motion.title,
                                   replay: IslandPreview.replaySeconds(for: motion)) { closing in
                IslandPreview(motion: motion, closing: closing)
            }
        }
    }

    var appsToRelaunch: [SettingsApp] {
        let running = NSWorkspace.shared.runningApplications
        let items = catalog().items.filter(\.isRunning)
        var owners = Set(items.compactMap { $0.key.bundleID })
        // A system key carries its AX identifier. Its catalog name comes from the owning
        // running app. Resolve it only when that name identifies one Apple bundle.
        for name in Set(items.filter { $0.key.bundleID == nil }.map(\.appName)) {
            let ids = Set(running.compactMap { app -> String? in
                guard let id = app.bundleIdentifier, id.hasPrefix("com.apple."), (app.localizedName ?? id) == name else { return nil }
                return id
            })
            if ids.count == 1 { owners.formUnion(ids) }
        }
        return running.compactMap { app -> SettingsApp? in
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  !app.isTerminated, app.bundleURL != nil, owners.remove(id) != nil else { return nil }
            return SettingsApp(bundleID: id, name: app.localizedName ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func applySpacing(_ preset: SpacingPreset) {
        guard preset != spacing else { return }
        spacing = preset
        // AppKit reads these on ordinary launches as well as from the relaunch arguments.
        UserDefaults.standard.set(preset.spacing, forKey: "NSStatusItemSpacing")
        UserDefaults.standard.set(preset.selectionPadding, forKey: "NSStatusItemSelectionPadding")
        // Settings has persisted MacState and is about to offer Later / Relaunch.
        // Keep its window alive through that choice before replacing this process.
        guard let window = NSApp.keyWindow else { finishSpacingChange(); return }
        guard sheetObservers.isEmpty else { return }
        for name in [NSWindow.didEndSheetNotification, NSWindow.willCloseNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishSpacingChange() }
            }
            sheetObservers.append(observer)
        }
    }

    func relaunch(_ apps: [SettingsApp]) {
        let requested = Set(apps.map(\.id)).intersection(appsToRelaunch.map(\.id))
        relaunchingApps = Task { [spacing] in
            for app in NSWorkspace.shared.runningApplications {
                guard let id = app.bundleIdentifier, requested.contains(id), let url = app.bundleURL else { continue }
                guard app.terminate() else {
                    coordinatorLog.error("Could not quit \(id) to apply spacing")
                    continue
                }
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(15)
                while !app.isTerminated, clock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard app.isTerminated else {
                    coordinatorLog.error("\(id) is still running after the request to quit")
                    continue
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.arguments = spacing.launchArguments
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration) }
                catch { coordinatorLog.error("Relaunching \(id): \(String(describing: error))") }
            }
        }
    }

    private func finishSpacingChange() {
        for observer in sheetObservers { NotificationCenter.default.removeObserver(observer) }
        sheetObservers.removeAll()
        Task {
            await relaunchingApps?.value
            do {
                try await store.waitForPendingSave()
                // Wait outside the app so the old hotkeys and dividers have been released.
                // All variable arguments are passed separately from the fixed shell program.
                let helper = Process()
                helper.executableURL = URL(filePath: "/bin/sh")
                helper.arguments = ["-c", """
                    while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done
                    shift
                    exec /usr/bin/open -n -a "$@"
                    """, "barflow-relaunch", String(ProcessInfo.processInfo.processIdentifier),
                    Bundle.main.bundlePath, "--args"] + spacing.launchArguments
                try helper.run()
                NSApp.terminate(nil)
            } catch { coordinatorLog.error("Relaunching BarFlow: \(String(describing: error))") }
        }
    }

    isolated deinit { for observer in sheetObservers { NotificationCenter.default.removeObserver(observer) } }
}

extension SpacingPreset {
    var launchArguments: [String] {
        ["-NSStatusItemSpacing", String(spacing), "-NSStatusItemSelectionPadding", String(selectionPadding)]
    }
}
