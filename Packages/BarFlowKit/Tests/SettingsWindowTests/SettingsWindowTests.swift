import AppShell
import BartopStore
import Foundation
import Testing
@testable import SettingsWindow

@MainActor @Suite struct SettingsWindowTests {
    @Test func repeatedShowReusesOnePresentation() {
        var made = 0
        var shown = 0
        let controller = SettingsWindowController {
            made += 1
            return { shown += 1 }
        }
        #expect(made == 0)
        controller.show()
        controller.show()
        #expect(made == 1)
        #expect(shown == 2)
    }

    @Test func aboutReadsApplicationVersionAndLinks() {
        let model = AboutSettingsModel(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "42"])
        #expect(model.version == "Version 1.2 (42)")
        #expect(model.project.lastPathComponent == "BarFlow")
        #expect(model.issues.lastPathComponent == "issues")
        #expect(AboutSettingsModel(info: [:]).version == "Development build")
    }

    @Test func launchAtLoginReflectsServiceIncludingApprovalAndFailure() async throws {
        let env = try await TestSettingsEnvironment()
        let model = GeneralSettingsModel(environment: env)
        env.fakeLogin.needsApproval = true
        try await model.setLogin(true)
        #expect(model.loginStatus == .requiresApproval)
        try await model.setLogin(false)
        #expect(model.loginStatus == .notRegistered)
        env.fakeLogin.fails = true
        await #expect(throws: CocoaError.self) { try await model.setLogin(true) }
        #expect(model.loginStatus == .notRegistered)
        #expect(!model.changingLogin)
        env.fakeLogin.status = .enabled
        model.refreshLogin()
        #expect(model.loginStatus == .enabled)
    }

    @Test func shelfPreferencesMergeWithExistingKeysAndDefaultMenuBehaviorIsOff() async throws {
        let env = try await TestSettingsEnvironment()
        let model = GeneralSettingsModel(environment: env)
        let initial = ShelfPreferences(settings: await env.store.snapshot.settings)
        #expect(initial.opening == .hover && !initial.isPinned && !initial.staysVisibleWhileMenuOpen)
        try await env.store.setShelfSettings(["anotherSetting": "unchanged"])
        for opening in ShelfOpening.allCases {
            try await model.setPreference(.opening(opening))
            #expect(ShelfPreferences(settings: await env.store.snapshot.settings).opening == opening)
        }
        async let pinned: Void = model.setPreference(.pinned(true))
        async let stays: Void = model.setPreference(.staysVisibleWhileMenuOpen(true))
        _ = try await (pinned, stays)
        let file = await env.store.snapshot.settings
        #expect(file.shelfSettings["anotherSetting"] == "unchanged")
        let prefs = ShelfPreferences(settings: file)
        #expect(prefs.opening == .hotkeyOnly && prefs.isPinned && prefs.staysVisibleWhileMenuOpen)
    }

    @Test func recordingReleasesBindingsAndRegistryConflictsCanBeRetried() async throws {
        let env = try await TestSettingsEnvironment()
        let model = GeneralSettingsModel(environment: env)
        model.updateBindings(HotkeySettings())
        #expect(env.registrar.registrations.count == 12)
        model.setRecording(true)
        #expect(env.registrar.registrations.isEmpty)
        model.setRecording(false)
        #expect(env.registrar.registrations.count == 12)

        try await env.store.setShortcuts(["unrelated": "preserved"])
        let shortcut = Shortcut(keyCode: 49, modifiers: [.command, .shift])
        env.registrar.blocked = [shortcut]
        try await model.setShortcut(.shelf(shortcut))
        #expect(model.conflicts.count == 1)
        #expect(model.conflicts.first?.contains("Shelf: ⇧⌘Space") == true)
        try await model.setShortcut(.switcher([.control, .command]))
        let file = await env.store.snapshot.settings
        #expect(file.shortcuts["unrelated"] == "preserved")
        let bindings = HotkeySettings(settings: file)
        #expect(bindings.shelfShortcut == shortcut)
        #expect(bindings.switcherModifiers == [.control, .command])
        env.registrar.blocked = []
        model.updateBindings(bindings, retry: true)
        #expect(model.conflicts.isEmpty && env.registrar.registrations.count == 12)
    }

    @Test func applyingSpacingCapturesExactlyTheAppsShownUntilConfirmed() async throws {
        let env = try await TestSettingsEnvironment()
        let apps = [SettingsApp(bundleID: "example.Mail", name: "Mail"), SettingsApp(bundleID: "example.Clock", name: "Clock")]
        env.appsToRelaunch = apps
        let model = AppearanceSettingsModel(environment: env)
        model.selection = .tight
        #expect(env.spacingChanges.isEmpty)
        try await model.apply(current: .default)
        #expect(await env.store.snapshot.macState.spacing == .tight)
        #expect(env.spacingChanges == [.tight])
        #expect(model.relaunchList == apps && env.relaunched.isEmpty)
        model.dismissList()
        model.relaunch()
        #expect(env.relaunched.isEmpty)
        try await model.apply(current: .tight)
        env.appsToRelaunch = []
        model.relaunch()
        model.relaunch()
        #expect(env.relaunched == [apps])
        try await model.apply(current: .tight)
        #expect(model.relaunchList == [])
        model.relaunch()
        #expect(env.relaunched == [apps])
    }
}
