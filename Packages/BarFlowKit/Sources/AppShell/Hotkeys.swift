import Carbon

/// Physical key codes keep shortcuts independent of the current keyboard layout.
public struct Shortcut: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let control = Self(rawValue: UInt32(controlKey))
        public static let option = Self(rawValue: UInt32(optionKey))
        public static let shift = Self(rawValue: UInt32(shiftKey))
        public static let command = Self(rawValue: UInt32(cmdKey))
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public struct HotkeySettings: Equatable, Codable, Sendable {
    public var shelfShortcut: Shortcut
    public var switcherModifiers: Shortcut.Modifiers

    public init(shelfShortcut: Shortcut = Shortcut(keyCode: UInt16(kVK_Space), modifiers: [.control, .option]),
                switcherModifiers: Shortcut.Modifiers = [.control, .option]) {
        self.shelfShortcut = shelfShortcut
        self.switcherModifiers = switcherModifiers
    }
}

public enum HotkeyAction: Hashable, Sendable {
    case toggleShelf, previousBartop, nextBartop
    case switchToBartop(Int)
}

@MainActor
public protocol HotkeyRegistering: AnyObject {
    func register(_ shortcut: Shortcut, pressed: @escaping @MainActor () -> Void) throws -> UInt32
    func unregister(_ token: UInt32) throws
}

public enum HotkeyError: Error, Equatable {
    case invalidModifiers, duplicateShortcut
    case carbon(OSStatus)
}

public struct HotkeyFailure {
    public let action: HotkeyAction
    public let shortcut: Shortcut
    public let error: any Error
}

@MainActor
public final class HotkeyRegistry {
    private struct Registration {
        var shortcut: Shortcut
        var token: UInt32
    }

    private let registrar: any HotkeyRegistering
    private let pressed: (HotkeyAction) -> Void
    private var active: [HotkeyAction: Registration] = [:]

    public init(registrar: any HotkeyRegistering = CarbonHotkeyRegistrar(),
                pressed: @escaping @MainActor (HotkeyAction) -> Void) {
        self.registrar = registrar
        self.pressed = pressed
    }

    /// Returns per-shortcut failures so Settings can identify conflicts. Reapplying retries missing shortcuts.
    public func apply(_ settings: HotkeySettings) -> [HotkeyFailure] {
        let modifiers = settings.switcherModifiers
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        var bindings: [(HotkeyAction, Shortcut)] = [
            (.toggleShelf, settings.shelfShortcut),
            (.previousBartop, Shortcut(keyCode: UInt16(kVK_LeftArrow), modifiers: modifiers)),
            (.nextBartop, Shortcut(keyCode: UInt16(kVK_RightArrow), modifiers: modifiers)),
        ]
        for (index, keyCode) in digits.enumerated() {
            bindings.append((.switchToBartop(index + 1), Shortcut(keyCode: UInt16(keyCode), modifiers: modifiers)))
        }
        let desired = Dictionary(uniqueKeysWithValues: bindings)
        var failures = remove { desired[$0] != $1 }
        for (action, shortcut) in bindings where active[action] == nil {
            do {
                let allowed: Shortcut.Modifiers = [.control, .option, .shift, .command]
                guard !shortcut.modifiers.isEmpty, allowed.isSuperset(of: shortcut.modifiers) else {
                    throw HotkeyError.invalidModifiers
                }
                guard !active.values.contains(where: { $0.shortcut == shortcut }) else {
                    throw HotkeyError.duplicateShortcut
                }
                let token = try registrar.register(shortcut) { [pressed] in pressed(action) }
                active[action] = Registration(shortcut: shortcut, token: token)
            } catch {
                failures.append(HotkeyFailure(action: action, shortcut: shortcut, error: error))
            }
        }
        return failures
    }

    public func stop() -> [HotkeyFailure] { remove { _, _ in true } }

    isolated deinit { _ = stop() }

    private func remove(where shouldRemove: (HotkeyAction, Shortcut) -> Bool) -> [HotkeyFailure] {
        var failures: [HotkeyFailure] = []
        for (action, registration) in active where shouldRemove(action, registration.shortcut) {
            do {
                try registrar.unregister(registration.token)
                active.removeValue(forKey: action)
            } catch {
                failures.append(HotkeyFailure(action: action, shortcut: registration.shortcut, error: error))
            }
        }
        return failures
    }
}

@MainActor
public final class CarbonHotkeyRegistrar: HotkeyRegistering {
    private static let signature: OSType = 0x42464C57 // BFLW
    private static var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    private var entries: [UInt32: (ref: EventHotKeyRef, pressed: @MainActor () -> Void)] = [:]

    public init() {}

    public func register(_ shortcut: Shortcut, pressed: @escaping @MainActor () -> Void) throws -> UInt32 {
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard result == noErr else { return result }
                // Carbon delivers application events on the main event loop.
                return MainActor.assumeIsolated {
                    let owner = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(context).takeUnretainedValue()
                    guard key.signature == CarbonHotkeyRegistrar.signature, let entry = owner.entries[key.id] else {
                        return OSStatus(eventNotHandledErr)
                    }
                    entry.pressed()
                    return noErr
                }
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw HotkeyError.carbon(status) }
        }

        Self.nextID += 1
        let id = EventHotKeyID(signature: Self.signature, id: Self.nextID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers.rawValue, id,
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else { throw HotkeyError.carbon(status) }
        entries[id.id] = (ref, pressed)
        return id.id
    }

    public func unregister(_ token: UInt32) throws {
        guard let entry = entries[token] else { return }
        let status = UnregisterEventHotKey(entry.ref)
        guard status == noErr else { throw HotkeyError.carbon(status) }
        entries.removeValue(forKey: token)
    }

    isolated deinit {
        for entry in entries.values { UnregisterEventHotKey(entry.ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
