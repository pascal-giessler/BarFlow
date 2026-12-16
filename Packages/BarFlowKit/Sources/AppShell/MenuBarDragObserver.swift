import AppKit
import CoreGraphics
import ItemEngine

public enum MenuBarDragEvent: Equatable, Sendable {
    case userDragBegan(at: CGPoint)
    case userDragEnded(at: Date)
    case cancelled
}

@MainActor
public protocol MenuBarDragObserving: AnyObject {
    var events: AsyncStream<MenuBarDragEvent> { get }
    func stop()
}

/// Tracks one left-button gesture. Marked events never advance or interrupt a user's drag.
struct MenuBarDragFilter {
    private var down: CGPoint?
    private var dragging = false

    mutating func receive(_ kind: CGEventType, at point: CGPoint, command: Bool,
                          sourceUserData: Int64, menuBars: [CGRect], time: Date) -> MenuBarDragEvent? {
        guard sourceUserData != barFlowEventMarker else { return nil }
        switch kind {
        case .leftMouseDown:
            let interrupted = dragging
            down = command && menuBars.contains(where: { $0.contains(point) }) ? point : nil
            dragging = false
            return interrupted ? .cancelled : nil
        case .leftMouseDragged:
            guard let down, command, !dragging else { return nil }
            dragging = true
            return .userDragBegan(at: down)
        case .leftMouseUp:
            let ended = dragging
            down = nil
            dragging = false
            return ended ? .userDragEnded(at: time) : nil
        default:
            return nil
        }
    }

    mutating func interrupt() -> MenuBarDragEvent? {
        let interrupted = dragging
        self = Self()
        return interrupted ? .cancelled : nil
    }
}

@MainActor
public final class MenuBarDragObserver: MenuBarDragObserving {
    public let events: AsyncStream<MenuBarDragEvent>
    private let worker: DragTapThread
    private let screens = NotificationObservations()

    public init() throws {
        let (events, continuation) = AsyncStream<MenuBarDragEvent>.makeStream()
        self.events = events
        let worker = DragTapThread(output: continuation)
        self.worker = worker
        worker.update(menuBars: Self.menuBars())
        screens.observe(NSApplication.didChangeScreenParametersNotification) {
            worker.update(menuBars: Self.menuBars())
        }
        try worker.start()
    }

    private static func menuBars() -> [CGRect] {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [] }
        return screens.map { screen in
            let frame = screen.frame
            let height = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness, frame.maxY - screen.visibleFrame.maxY)
            return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: height)
        }
    }

    public func stop() { worker.stop() }
    deinit { worker.stop() }
}

/// Only the tap thread touches the filter. The lock protects screen changes and run-loop teardown.
private final class DragTapThread: @unchecked Sendable {
    private let output: AsyncStream<MenuBarDragEvent>.Continuation
    private let lock = NSLock()
    private var menuBars: [CGRect] = []
    private var loop: CFRunLoop?
    private var stopped = false
    private var filter = MenuBarDragFilter()
    private var port: CFMachPort?

    init(output: AsyncStream<MenuBarDragEvent>.Continuation) { self.output = output }

    func update(menuBars: [CGRect]) { lock.withLock { self.menuBars = menuBars } }

    func start() throws {
        let kinds: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                 eventsOfInterest: mask, callback: { _, kind, event, info in
            if let info {
                Unmanaged<DragTapThread>.fromOpaque(info).takeUnretainedValue().receive(kind, event)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard port != nil else { throw EventTapError.unavailable }
        let thread = Thread { self.run() }
        thread.name = "BarFlow Menu bar drags"
        thread.start()
    }

    private func receive(_ kind: CGEventType, _ event: CGEvent) {
        if kind == .tapDisabledByTimeout || kind == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            if let change = filter.interrupt() { output.yield(change) }
            return
        }
        if let change = filter.receive(kind, at: event.location, command: event.flags.contains(.maskCommand),
                                       sourceUserData: event.getIntegerValueField(.eventSourceUserData),
                                       menuBars: lock.withLock { menuBars }, time: .now) {
            output.yield(change)
        }
    }

    private func run() {
        guard let port else { return }
        let current = CFRunLoopGetCurrent()!
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(current, source, .defaultMode)
        let active = lock.withLock {
            loop = current
            return !stopped
        }
        if active { CFRunLoopRun() }
        lock.withLock { loop = nil }
        CFMachPortInvalidate(port)
        CFRunLoopRemoveSource(current, source, .defaultMode)
        output.finish()
    }

    func stop() {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            guard let loop else { return }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
        }
    }
}
