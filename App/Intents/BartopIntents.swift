import AppIntents

struct SwitchToBartopIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch to Bartop"
    static let openAppWhenRun = false
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Bartop") var bartop: BartopEntity
    static var parameterSummary: some ParameterSummary { Summary("Switch to \(\.$bartop)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await BarFlowShortcuts.runningCoordinator().switchToBartop(id: bartop.id).value
        return .result()
    }
}

struct NextBartopIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Bartop"
    static let openAppWhenRun = false
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult {
        try await BarFlowShortcuts.runningCoordinator().switchToNextBartop().value
        return .result()
    }
}

struct PreviousBartopIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Bartop"
    static let openAppWhenRun = false
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult {
        try await BarFlowShortcuts.runningCoordinator().switchToPreviousBartop().value
        return .result()
    }
}

struct ToggleShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Shelf"
    static let openAppWhenRun = false
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult {
        try BarFlowShortcuts.runningCoordinator().toggleShelf()
        return .result()
    }
}

struct BarFlowAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SwitchToBartopIntent(), phrases: ["Switch to \(.applicationName) Bartop"],
                    shortTitle: "Switch to Bartop", systemImageName: "menubar.rectangle")
        AppShortcut(intent: NextBartopIntent(), phrases: ["Next Bartop in \(.applicationName)"],
                    shortTitle: "Next Bartop", systemImageName: "arrow.right")
        AppShortcut(intent: PreviousBartopIntent(), phrases: ["Previous Bartop in \(.applicationName)"],
                    shortTitle: "Previous Bartop", systemImageName: "arrow.left")
        AppShortcut(intent: ToggleShelfIntent(), phrases: ["Toggle the Shelf in \(.applicationName)"],
                    shortTitle: "Toggle Shelf", systemImageName: "rectangle.topthird.inset.filled")
    }
}
