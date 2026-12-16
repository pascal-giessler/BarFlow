import AppKit
import AppShell
import BartopStore
import SettingsWindow

@MainActor
protocol MenuPresenting: AnyObject {
    var checkForUpdates: (@MainActor () -> Void)? { get set }
    var onResume: () -> Void { get set }
    var onShowSettings: () -> Void { get set }
    var onShowShelf: () -> Void { get set }
    var onEditBartop: () -> Void { get set }
    var onSelectBartop: (UUID) -> Void { get set }
    func updateIcon(isVisible: Bool, badgeCount: Int)
    func update(bartops: [Bartop], activeID: UUID?, manager: ManagerState, heldReason: String?,
                needsAccessibility: Bool, shortcuts: HotkeySettings)
}

@MainActor
final class OwnIcon: NSObject, MenuPresenting {
    private let quitManager: @MainActor (String) -> Void
    private let installMenu: (NSMenu) -> Void
    private let installIcon: (Bool, NSImage?, String) -> Void
    private var preferredAppearance = (visible: true, count: 0)
    private var showingPause = false
    private var appearance: (visible: Bool, count: Int)?
    var checkForUpdates: (@MainActor () -> Void)?
    var onResume: () -> Void = {}
    var onShowSettings: () -> Void = {}
    var onShowShelf: () -> Void = {}
    var onEditBartop: () -> Void = {}
    var onSelectBartop: (UUID) -> Void = { _ in }

    override convenience init() {
        let name = "BarFlow"
        let key = "NSStatusItem Preferred Position \(name)"
        if UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(0.0, forKey: key)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = name
        self.init(installMenu: { item.menu = $0 }, installIcon: { visible, image, label in
            item.button?.image = image
            item.button?.toolTip = label
            item.button?.setAccessibilityLabel(label)
            if item.isVisible != visible { item.isVisible = visible }
        })
        updateIcon(isVisible: true, badgeCount: 0)
    }

    init(installMenu: @escaping (NSMenu) -> Void,
         quitManager: @escaping @MainActor (String) -> Void = MenuBarManagerMonitor.requestQuit(of:),
         installIcon: @escaping (Bool, NSImage?, String) -> Void = { _, _, _ in }) {
        self.quitManager = quitManager
        self.installMenu = installMenu
        self.installIcon = installIcon
    }

    func updateIcon(isVisible: Bool, badgeCount: Int) {
        preferredAppearance = (isVisible, badgeCount)
        renderIcon()
    }

    private func renderIcon() {
        let isVisible = preferredAppearance.visible || showingPause
        let count = preferredAppearance.visible ? preferredAppearance.count : 0
        guard appearance?.visible != isVisible || appearance?.count != count else { return }
        appearance = (isVisible, count)
        let label = switch count {
        case 0: "BarFlow"
        case 1: "BarFlow, 1 changed Menu bar item"
        default: "BarFlow, \(count) changed Menu bar items"
        }
        let symbol = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: label)
        guard count > 0, let symbol else {
            installIcon(isVisible, symbol, label)
            return
        }
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: 1, width: 18, height: 15))
            let dot = NSRect(x: 14, y: 12, width: 6, height: 6)
            NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            NSGraphicsContext.current?.cgContext.setBlendMode(.normal)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        installIcon(isVisible, image, label)
    }

    func update(bartops: [Bartop], activeID: UUID?, manager: ManagerState, heldReason: String? = nil,
                needsAccessibility: Bool = false, shortcuts: HotkeySettings) {
        let menu = NSMenu(title: "BarFlow")
        @discardableResult
        func command(_ title: String, _ symbol: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            if action != #selector(NSApplication.terminate(_:)) { item.target = self }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }

        @discardableResult
        func notice(_ title: String, symbol: String) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = false
            return item
        }

        // Option expands a pause reason in place. Help also exposes the detail without a keyboard.
        func pause(_ summary: String, detail: String) {
            let item = notice(summary, symbol: "pause.circle")
            item.keyEquivalentModifierMask = []
            item.toolTip = detail
            item.setAccessibilityHelp(detail)
            let expanded = notice(detail, symbol: "pause.circle")
            expanded.keyEquivalentModifierMask = .option
            expanded.isAlternate = true
        }

        if needsAccessibility {
            menu.addItem(.sectionHeader(title: "Accessibility"))
            notice("Remove older BarFlow entries and add this copy", symbol: "accessibility")
            menu.addItem(.separator())
        }
        let show = command("Show Shelf", "rectangle.bottomthird.inset.filled", #selector(showShelf),
                           key: shortcuts.shelfShortcut.menuKeyEquivalent)
        show.keyEquivalentModifierMask = shortcuts.shelfShortcut.modifiers.menuFlags
        command("Edit Bartop…", "pencil", #selector(editBartop))

        if !bartops.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Bartops"))
        }
        for (index, bartop) in bartops.enumerated() {
            let entry = command(bartop.name, bartop.icon, #selector(selectBartop(_:)),
                                key: index < 9 ? String(index + 1) : "")
            entry.representedObject = bartop.id
            entry.keyEquivalentModifierMask = shortcuts.switcherModifiers.menuFlags
            entry.state = bartop.id == activeID ? .on : .off
        }

        if manager != .resumed || heldReason != nil { menu.addItem(.separator()) }
        switch manager {
        case .pausedForManager(let name):
            notice("Paused while \(name) is open", symbol: "pause.circle")
            command("Quit \(name)", "power", #selector(quitRunningManager(_:))).representedObject = name
        case .pausedForOrderChanges:
            pause("Paused while items change order",
                  detail: "BarFlow paused because something keeps rearranging the Menu bar")
        case .resumed: break
        }
        if let heldReason {
            notice(heldReason, symbol: "pause.circle")
        }
        if heldReason != nil || manager == .pausedForOrderChanges {
            command("Resume", "play.fill", #selector(resume))
        }

        menu.addItem(.separator())
        command("Settings…", "gearshape", #selector(settings), key: ",")
        if checkForUpdates != nil {
            command("Check for Updates…", "arrow.clockwise", #selector(checkUpdates))
        }
        command("Quit BarFlow", "power", #selector(NSApplication.terminate(_:)), key: "q")
        installMenu(menu)
        // Keep the pause action reachable even when the user normally hides BarFlow’s icon.
        let paused = heldReason != nil || manager != .resumed
        if showingPause != paused {
            showingPause = paused
            renderIcon()
        }
    }

    @objc private func quitRunningManager(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { quitManager(name) }
    }
    @objc private func resume() { onResume() }
    @objc private func checkUpdates() { checkForUpdates?() }
    @objc private func showShelf() { onShowShelf() }
    @objc private func editBartop() { onEditBartop() }
    @objc private func settings() { onShowSettings() }
    @objc private func selectBartop(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onSelectBartop(id) }
    }
}

private extension Shortcut.Modifiers {
    var menuFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }
}
