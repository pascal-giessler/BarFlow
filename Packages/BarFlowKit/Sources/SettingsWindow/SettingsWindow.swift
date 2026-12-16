import AppKit
import AppShell
import BartopStore
import SwiftUI

/// Retain one controller in the app coordinator. The first call creates the window.
@MainActor
public final class SettingsWindowController {
    private let makePresentation: @MainActor () -> @MainActor () -> Void
    private lazy var present = makePresentation()

    public convenience init(environment: any SettingsEnvironment) {
        self.init {
            let model = SettingsWindowModel(environment: environment)
            let hosting = NSHostingController(rootView: SettingsWindowView(model: model))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "BarFlow Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.contentMinSize = NSSize(width: 720, height: 480)
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 840, height: 624))
            window.center()
            window.setFrameAutosaveName("BarFlow Settings")
            return {
                if window.isMiniaturized { window.deminiaturize(nil) }
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                model.general.refreshLogin()
            }
        }
    }

    init(makePresentation: @escaping @MainActor () -> @MainActor () -> Void) {
        self.makePresentation = makePresentation
    }

    public func show() { present() }
}

enum SettingsSection: String, CaseIterable {
    case general = "General", bartops = "Bartops", arrange = "Arrange items"
    case appearance = "Appearance", sync = "Sync", about = "About"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .bartops: "square.stack.3d.up"
        case .arrange: "rectangle.3.group"
        case .appearance: "paintbrush"
        case .sync: "arrow.triangle.2.circlepath.icloud"
        case .about: "info.circle"
        }
    }
}

@MainActor @Observable
final class SettingsWindowModel {
    let store: BartopStore
    let environment: any SettingsEnvironment
    let general: GeneralSettingsModel
    let bartops: BartopsSettingsModel
    let appearance: AppearanceSettingsModel
    let sync: SyncSettingsModel
    let about = AboutSettingsModel()
    var snapshot: BartopSnapshot?
    var errorMessage: String?

    init(environment: any SettingsEnvironment, documents: any SettingsDocuments = LocalSettingsDocuments()) {
        self.environment = environment
        store = environment.store
        general = GeneralSettingsModel(environment: environment)
        bartops = BartopsSettingsModel(store: store, documents: documents)
        appearance = AppearanceSettingsModel(environment: environment)
        sync = SyncSettingsModel(store: store)
    }

    func observe() async {
        for await current in await store.changes() {
            if Task.isCancelled { break }
            snapshot = current
            general.updateBindings(HotkeySettings(settings: current.settings))
        }
    }

    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { errorMessage = settingsErrorMessage(error) }
        }
    }
}

private struct SettingsWindowView: View {
    @Bindable var model: SettingsWindowModel
    @State private var section: SettingsSection? = .general
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, id: \.self, selection: $section) { entry in
                Label(entry.rawValue, systemImage: entry.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .frame(minHeight: 28)
                    .tag(entry)
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Settings sections")
            .navigationSplitViewColumnWidth(min: 168, ideal: 192, max: 224)
        } detail: {
            VStack(spacing: 0) {
                if let snapshot = model.snapshot {
                    if let notice = snapshot.fileStatus.notice ?? snapshot.saveError.map({ "Couldn’t save settings. \($0)" }) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Label(notice, systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if snapshot.saveError != nil, snapshot.fileStatus == .writable {
                                Button("Retry save") { model.perform { try await model.store.retrySave() } }
                            } else if section != .sync {
                                Button("Open Sync") { section = .sync }
                            }
                        }
                        .padding(16)
                        Divider()
                    }
                    detail(snapshot)
                } else {
                    ProgressView("Loading settings…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .formStyle(.grouped)
            .controlSize(.large)
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle((section ?? .general).rawValue)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 720, minHeight: 480)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .task { await model.observe() }
        .alert("BarFlow Settings", isPresented: Binding(get: { model.errorMessage != nil },
                                                       set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(model.errorMessage ?? "") }
    }

    @ViewBuilder private func detail(_ snapshot: BartopSnapshot) -> some View {
        switch section ?? .general {
        case .general: GeneralSettingsView(model: model.general, snapshot: snapshot, perform: model.perform)
        case .bartops:
            BartopsSettingsView(model: model.bartops, snapshot: snapshot, perform: model.perform) {
                section = .arrange
            }
        case .appearance:
            AppearanceSettingsView(model: model.appearance, current: snapshot.macState.spacing,
                                   animation: ShelfPreferences(settings: snapshot.settings).openingAnimation,
                                   writable: snapshot.fileStatus == .writable, perform: model.perform)
        case .sync: SyncSettingsView(model: model.sync, snapshot: snapshot, perform: model.perform)
        case .arrange:
            ArrangeSettingsView(name: snapshot.activeBartop.name,
                                content: model.environment.arrangeSettings(for: snapshot.activeBartop.id),
                                perform: model.perform)
                .id(snapshot.activeBartop.id)
                .disabled(snapshot.fileStatus != .writable)
        case .about:
            Form {
                Section {
                    HStack(spacing: 16) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("BarFlow").font(.title2.weight(.semibold))
                            Text(model.about.version).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 8)
                }
                Section("Support") {
                    Link(destination: model.about.project) { Label("Project website", systemImage: "safari") }
                    Link(destination: model.about.issues) { Label("Report an issue", systemImage: "bubble.left") }
                }
            }
        }
    }
}

typealias PerformSettingsAction = (@escaping @MainActor () async throws -> Void) -> Void
