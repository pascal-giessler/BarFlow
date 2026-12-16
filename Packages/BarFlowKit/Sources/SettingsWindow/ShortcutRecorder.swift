import AppKit
import AppShell
import Carbon
import SwiftUI

extension Shortcut.Modifiers {
    init(eventFlags: NSEvent.ModifierFlags) {
        self.init()
        if eventFlags.contains(.control) { insert(.control) }
        if eventFlags.contains(.option) { insert(.option) }
        if eventFlags.contains(.shift) { insert(.shift) }
        if eventFlags.contains(.command) { insert(.command) }
    }

    var symbols: String {
        [(Self.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .compactMap { contains($0.0) ? $0.1 : nil }.joined()
    }
}

extension Shortcut {
    @MainActor var displayName: String { modifiers.symbols + keyName }

    /// Key equivalents use AppKit's function characters, not the glyphs shown in Settings.
    @MainActor package var menuKeyEquivalent: String { menuKey { layoutCharacter } }

    private var specialKey: (name: String, equivalent: String)? {
        switch Int(keyCode) {
        case kVK_Space: return ("Space", " ")
        case kVK_LeftArrow: return ("←", "\u{f702}")
        case kVK_RightArrow: return ("→", "\u{f703}")
        case kVK_UpArrow: return ("↑", "\u{f700}")
        case kVK_DownArrow: return ("↓", "\u{f701}")
        case kVK_Return: return ("↩", "\r")
        case kVK_ANSI_KeypadEnter: return ("↩", "\u{3}")
        case kVK_Tab: return ("⇥", "\t")
        case kVK_Delete: return ("⌫", "\u{8}")
        case kVK_ForwardDelete: return ("⌦", "\u{7f}")
        case kVK_Home: return ("↖", "\u{f729}")
        case kVK_End: return ("↘", "\u{f72b}")
        case kVK_PageUp: return ("⇞", "\u{f72c}")
        case kVK_PageDown: return ("⇟", "\u{f72d}")
        default: break
        }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        guard let index = functionKeys.firstIndex(of: Int(keyCode)) else { return nil }
        return ("F\(index + 1)", String(UnicodeScalar(NSF1FunctionKey + index)!))
    }

    func menuKey(translate: () -> String?) -> String {
        if let specialKey { return specialKey.equivalent }
        guard let key = translate()?.lowercased(), key.utf16.count == 1 else { return "" }
        return key
    }

    @MainActor private var keyName: String {
        specialKey?.name ?? layoutCharacter?.uppercased() ?? "Key \(keyCode)"
    }

    @MainActor private var layoutCharacter: String? {
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        if let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKey: UInt32 = 0
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 8)
            let result = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, buffer.count, &length, &buffer)
            if result == noErr, length > 0 { return String(decoding: buffer.prefix(length), as: UTF16.self) }
        }
        return nil
    }
}

/// The same physical input drives capture regardless of keyboard layout.
struct ShortcutCapture {
    enum Kind { case shelf, switcher }
    enum Result: Equatable { case waiting, cancelled, recorded(ShortcutChange) }

    let kind: Kind
    private var held: Shortcut.Modifiers = []
    private var needsModifier = false

    init(kind: Kind) { self.kind = kind }

    var prompt: String {
        switch kind {
        case .shelf: needsModifier ? "Include a modifier…" : "Press a shortcut…"
        case .switcher: held.isEmpty ? "Hold modifiers…" : "Release \(held.symbols)"
        }
    }

    mutating func keyDown(_ code: UInt16, modifiers: Shortcut.Modifiers) -> Result {
        if Int(code) == kVK_Escape { return .cancelled }
        guard kind == .shelf else { return .waiting }
        needsModifier = modifiers.isEmpty
        guard !needsModifier else { return .waiting }
        return .recorded(.shelf(Shortcut(keyCode: code, modifiers: modifiers)))
    }

    mutating func flagsChanged(_ current: Shortcut.Modifiers) -> Result {
        guard kind == .switcher else { return .waiting }
        if !current.isSuperset(of: held) { return .recorded(.switcher(held)) }
        held = current
        return .waiting
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let kind: ShortcutCapture.Kind
    let value: String
    let record: (ShortcutChange) -> Void
    let recordingChanged: (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric private var fontSize: CGFloat = NSFont.systemFontSize

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.target = button
        button.action = #selector(RecorderButton.toggleRecording)
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.kind = kind
        button.value = value
        button.record = record
        button.recordingChanged = recordingChanged
        button.isEnabled = isEnabled
        if !isEnabled { button.finish() }
        button.font = .systemFont(ofSize: fontSize)
        button.setAccessibilityLabel(kind == .shelf ? "Record Shelf shortcut" : "Record Bartop switcher modifiers")
        button.toolTip = "Click to record. Press Escape to cancel."
        button.updateTitle()
    }
}

/// Receives input only while this control has focus in the key window.
final class RecorderButton: NSButton {
    var kind: ShortcutCapture.Kind = .shelf
    var value = ""
    var record: ((ShortcutChange) -> Void)?
    var recordingChanged: ((Bool) -> Void)?
    private var capture: ShortcutCapture?

    override var acceptsFirstResponder: Bool { true }

    @objc func toggleRecording() {
        guard capture == nil else { finish(); return }
        guard window?.makeFirstResponder(self) == true else { return }
        capture = ShortcutCapture(kind: kind)
        recordingChanged?(true)
        updateTitle()
    }

    func updateTitle() {
        title = capture?.prompt ?? value
        setAccessibilityValue(title)
        setAccessibilityHelp("Press Escape to cancel recording.")
    }

    func finish() {
        guard capture != nil else { return }
        capture = nil
        updateTitle()
        recordingChanged?(false)
    }

    override func resignFirstResponder() -> Bool {
        finish()
        return super.resignFirstResponder()
    }

    @objc private func windowResignedKey(_ notification: Notification) { finish() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        finish()
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)), name: NSWindow.didResignKeyNotification,
                                                   object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard capture != nil, window?.firstResponder === self, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard capture != nil else { super.keyDown(with: event); return }
        guard !event.isARepeat else { return }
        let result = capture?.keyDown(event.keyCode, modifiers: .init(eventFlags: event.modifierFlags))
        handle(result)
    }

    override func flagsChanged(with event: NSEvent) {
        guard capture != nil else { super.flagsChanged(with: event); return }
        let result = capture?.flagsChanged(.init(eventFlags: event.modifierFlags))
        handle(result)
    }

    private func handle(_ result: ShortcutCapture.Result?) {
        switch result {
        case .waiting: updateTitle()
        case .cancelled: finish()
        case .recorded(let change):
            finish()
            record?(change)
        case nil: break
        }
    }
}
