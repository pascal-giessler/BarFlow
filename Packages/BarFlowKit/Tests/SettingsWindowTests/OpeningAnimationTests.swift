import BartopStore
import Testing
@testable import SettingsWindow

@MainActor @Test func showOnShelfIsOfferedOnlyWhereTheAppCanShowIt() async throws {
    let environment = try await TestSettingsEnvironment()
    let appearance = AppearanceSettingsModel(environment: environment)
    #expect(!appearance.canPreviewShelf)
    environment.canPreviewShelf = true
    appearance.previewShelf()
    #expect(appearance.canPreviewShelf)
    #expect(environment.shelfPreviews == 1)
}

@MainActor @Test func animationDefaultsToLiquidAndMergesWithGeneralSettings() async throws {
    let environment = try await TestSettingsEnvironment()
    let appearance = AppearanceSettingsModel(environment: environment)
    let general = GeneralSettingsModel(environment: environment)
    #expect(ShelfPreferences(settings: await environment.store.snapshot.settings).openingAnimation == "liquid")
    async let animation: Void = appearance.setAnimation("ripple")
    async let opening: Void = general.setPreference(.opening(.click))
    _ = try await (animation, opening)
    let saved = await environment.store.snapshot.settings
    #expect(saved.shelfSettings["openingAnimation"] == "ripple")
    #expect(ShelfPreferences(settings: saved).opening == .click)
    #expect(ShelfPreferences(settings: saved).openingAnimation == "ripple")
}
