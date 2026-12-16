import Carbon
import CoreGraphics
import Foundation
import Testing
@testable import AppShell

@MainActor
private final class FakeRegistrar: HotkeyRegistering {
    var blocked: Set<Shortcut> = []
    var callbacks: [Shortcut: @MainActor () -> Void] = [:]
    var tokens: [UInt32: Shortcut] = [:]
    var registrations: UInt32 = 0
    var removals = 0

    func register(_ shortcut: Shortcut, pressed: @escaping @MainActor () -> Void) throws -> UInt32 {
        guard !blocked.contains(shortcut), callbacks[shortcut] == nil else {
            throw HotkeyError.carbon(OSStatus(eventHotKeyExistsErr))
        }
        registrations += 1
        callbacks[shortcut] = pressed
        tokens[registrations] = shortcut
        return registrations
    }

    func unregister(_ token: UInt32) throws {
        let removed = tokens.removeValue(forKey: token)
        let shortcut = try #require(removed)
        callbacks.removeValue(forKey: shortcut)
        removals += 1
    }
}

@Suite @MainActor struct HotkeyTests {
    @Test func settingsRoundTripAndModifierRelease() throws {
        let custom = Shortcut(keyCode: 42, modifiers: [.command, .shift])
        let settings = HotkeySettings(shelfShortcut: custom, switcherModifiers: [.control, .option])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(HotkeySettings.self, from: data) == settings)
        let held = Shortcut.Modifiers(flags: [.maskControl, .maskAlternate, .maskAlphaShift])
        #expect(SwitcherInputEvent.flagsChanged(held).holds(settings.switcherModifiers))
        #expect(!SwitcherInputEvent.flagsChanged(.control).holds(settings.switcherModifiers))
        #expect(SwitcherInputEvent.leftMouseDragged(.zero, .command).holds(.command))
    }

    @Test func defaultsDispatchAndReregistration() throws {
        let registrar = FakeRegistrar()
        var received: [HotkeyAction] = []
        let registry = HotkeyRegistry(registrar: registrar) { received.append($0) }
        var settings = HotkeySettings()
        #expect(registry.apply(settings).isEmpty)
        #expect(registry.apply(settings).isEmpty)
        #expect(registrar.registrations == 12)

        let codes = [kVK_Space, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                     kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for code in codes {
            let press = try #require(registrar.callbacks[Shortcut(keyCode: UInt16(code), modifiers: [.control, .option])])
            press()
        }
        #expect(received == [.toggleShelf, .previousBartop, .nextBartop] + (1...9).map(HotkeyAction.switchToBartop))

        let oldShelf = settings.shelfShortcut
        settings.shelfShortcut = Shortcut(keyCode: 10, modifiers: [.command, .option])
        #expect(registry.apply(settings).isEmpty)
        #expect(registrar.registrations == 13 && registrar.removals == 1)
        #expect(registrar.callbacks[oldShelf] == nil)
        settings.switcherModifiers = [.command, .shift]
        #expect(registry.apply(settings).isEmpty)
        #expect(registrar.registrations == 24 && registrar.removals == 12)
        #expect(registrar.callbacks.count == 12)
        #expect(registry.stop().isEmpty)
        #expect(registrar.tokens.isEmpty && registrar.callbacks.isEmpty)
    }

    @Test func reportsConflictAndRetriesOnlyMissingBinding() {
        let registrar = FakeRegistrar()
        let settings = HotkeySettings()
        registrar.blocked.insert(settings.shelfShortcut)
        let registry = HotkeyRegistry(registrar: registrar) { _ in }
        let failures = registry.apply(settings)
        #expect(failures.map(\.action) == [.toggleShelf])
        #expect(failures.first?.shortcut == settings.shelfShortcut)
        #expect(failures.first?.error as? HotkeyError == .carbon(OSStatus(eventHotKeyExistsErr)))
        #expect(registrar.tokens.count == 11)
        registrar.blocked = []
        #expect(registry.apply(settings).isEmpty)
        #expect(registrar.registrations == 12 && registrar.removals == 0)
    }
}
