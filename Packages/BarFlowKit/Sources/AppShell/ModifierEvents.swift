import CoreGraphics
import Foundation

public enum SwitcherInputEvent: Sendable, Equatable {
    case flagsChanged(Shortcut.Modifiers)
    case leftMouseDown(CGPoint, Shortcut.Modifiers)
    case leftMouseDragged(CGPoint, Shortcut.Modifiers)
    case leftMouseUp(CGPoint, Shortcut.Modifiers)

    public var modifiers: Shortcut.Modifiers {
        switch self {
        case let .flagsChanged(flags), let .leftMouseDown(_, flags),
             let .leftMouseDragged(_, flags), let .leftMouseUp(_, flags): flags
        }
    }

    /// The Bartop switcher commits when either required modifier is released.
    public func holds(_ required: Shortcut.Modifiers) -> Bool { modifiers.isSuperset(of: required) }
}

extension Shortcut.Modifiers {
    init(flags: CGEventFlags) {
        self.init()
        if flags.contains(.maskControl) { insert(.control) }
        if flags.contains(.maskAlternate) { insert(.option) }
        if flags.contains(.maskShift) { insert(.shift) }
        if flags.contains(.maskCommand) { insert(.command) }
    }
}

public protocol SwitcherInputListening: Sendable {
    var events: AsyncStream<SwitcherInputEvent> { get }
    func stop()
}

public enum EventTapError: Error { case unavailable }

/// Create after Accessibility is granted. Retain the listener for the lifetime of the switcher or drag watcher.
public final class ModifierEventTap: SwitcherInputListening {
    public let events: AsyncStream<SwitcherInputEvent>
    private let worker: TapWorker

    public init(includeMouseEvents: Bool = false) throws {
        let (events, continuation) = AsyncStream<SwitcherInputEvent>.makeStream()
        self.events = events
        worker = TapWorker(continuation: continuation)
        try worker.start(includeMouseEvents: includeMouseEvents)
        continuation.onTermination = { [weak worker] _ in worker?.stop() }
    }

    public func stop() { worker.stop() }
    deinit { stop() }
}

/// The port is installed before starting the thread. Only the tap thread handles events.
/// The lock synchronizes publication of its run loop with cancellation from another thread.
private final class TapWorker: @unchecked Sendable {
    private let continuation: AsyncStream<SwitcherInputEvent>.Continuation
    private let lock = NSLock()
    private var stopped = false
    private var loop: CFRunLoop?
    private var port: CFMachPort?

    init(continuation: AsyncStream<SwitcherInputEvent>.Continuation) { self.continuation = continuation }

    func start(includeMouseEvents: Bool) throws {
        var types: [CGEventType] = [.flagsChanged]
        if includeMouseEvents { types += [.leftMouseDown, .leftMouseDragged, .leftMouseUp] }
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                            options: .listenOnly, eventsOfInterest: mask, callback: { _, kind, event, info in
            if let info {
                Unmanaged<TapWorker>.fromOpaque(info).takeUnretainedValue().receive(kind, event)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { throw EventTapError.unavailable }
        self.port = port
        let thread = Thread { self.run() }
        thread.name = "BarFlow modifier events"
        thread.start()
    }

    private func receive(_ kind: CGEventType, _ event: CGEvent) {
        if kind == .tapDisabledByTimeout || kind == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        let flags = Shortcut.Modifiers(flags: event.flags)
        switch kind {
        case .flagsChanged: continuation.yield(.flagsChanged(flags))
        case .leftMouseDown: continuation.yield(.leftMouseDown(event.location, flags))
        case .leftMouseDragged: continuation.yield(.leftMouseDragged(event.location, flags))
        case .leftMouseUp: continuation.yield(.leftMouseUp(event.location, flags))
        default: break
        }
    }

    private func run() {
        guard let port else { return }
        let current = CFRunLoopGetCurrent()!
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(current, source, .defaultMode)
        let shouldRun = lock.withLock {
            loop = current
            return !stopped
        }
        if shouldRun { CFRunLoopRun() }
        lock.withLock { loop = nil }
        CFMachPortInvalidate(port)
        CFRunLoopRemoveSource(current, source, .defaultMode)
        continuation.finish()
    }

    func stop() {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            guard let loop else { return }
            // A queued block also handles cancellation just before CFRunLoopRun starts.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
        }
    }
}
