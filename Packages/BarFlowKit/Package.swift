// swift-tools-version: 6.2
// BarFlowKit: every module from the build approach except the App shell, which is the Xcode app target.
// The target dependencies below are the seam rules; a forbidden import fails to compile.
import PackageDescription

let package = Package(
    name: "BarFlowKit",
    platforms: [.macOS(.v26)],
    products: [
        // One product, so the app links a single package product; the targets still enforce the seams.
        .library(name: "BarFlowKit", targets: [
            "ItemIdentity", "ItemEngine", "Engine26", "Engine27", "BartopStore", "Arranger", "ItemImages", "Shelf",
            "Switcher", "AppShell", "SettingsWindow", "AppCoordinator",
        ]),
    ],
    targets: [
        // Stable item keys. Depends on nothing.
        .target(name: "ItemIdentity"),
        // The seam: catalog, placement, open. Protocols and value types only, no private API.
        .target(name: "ItemEngine", dependencies: ["ItemIdentity"]),
        // macOS 26 engine. The only target that may use private API or anything version-specific.
        .target(name: "Engine26", dependencies: ["ItemEngine", "ItemIdentity"]),
        // macOS 27 engine: interface and known constraints only.
        .target(name: "Engine27", dependencies: ["ItemEngine", "ItemIdentity"]),
        // Bartops, the active Bartop, the settings file.
        .target(name: "BartopStore", dependencies: ["ItemIdentity"]),
        // Difference between the current layout and a Bartop, as engine moves. Pure.
        .target(name: "Arranger", dependencies: ["ItemEngine", "BartopStore", "ItemIdentity"]),
        // App icons always; ScreenCaptureKit captures with Screen Recording.
        .target(name: "ItemImages", dependencies: ["ItemEngine", "ItemIdentity"]),
        // The Island. Talks only to the catalog, ItemImages and ItemEngine.open — never to an engine or BartopStore.
        .target(name: "Shelf", dependencies: ["ItemEngine", "ItemImages", "ItemIdentity"]),

        // The Bartop switcher HUD: Bartop cards, held open like ⌘Tab.
        .target(name: "Switcher", dependencies: ["BartopStore", "ItemIdentity"]),
        // App shell services: hotkeys, permission monitoring, launch at login, other managers.
        // The app target only composes these; it holds no logic of its own.
        .target(name: "AppShell", dependencies: ["ItemEngine", "ItemIdentity"]),
        // The Settings window: Bartops, Appearance, Sync, General. Never talks to an engine.
        .target(name: "SettingsWindow", dependencies: ["BartopStore", "AppShell", "ItemIdentity"]),
        // Composes every module into the running app; the only code besides App/ that picks an engine.
        // Lives in the package so its logic builds and tests with `swift test`.
        .target(name: "AppCoordinator", dependencies: [
            "ItemIdentity", "ItemEngine", "Engine26", "Engine27", "BartopStore", "Arranger",
            "ItemImages", "Shelf", "Switcher", "AppShell", "SettingsWindow",
        ]),

        .testTarget(name: "ItemIdentityTests", dependencies: ["ItemIdentity"]),
        .testTarget(name: "Engine26Tests", dependencies: ["Engine26", "ItemEngine", "ItemIdentity"]),
        .testTarget(name: "ItemImagesTests", dependencies: ["ItemImages", "ItemEngine", "ItemIdentity"]),
        .testTarget(name: "ShelfTests", dependencies: ["Shelf", "ItemEngine", "ItemImages", "ItemIdentity"]),
        .testTarget(name: "SwitcherTests", dependencies: ["Switcher", "BartopStore", "ItemIdentity"]),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell", "ItemEngine", "ItemIdentity"]),
        .testTarget(name: "SettingsWindowTests", dependencies: ["SettingsWindow", "BartopStore", "AppShell", "ItemIdentity"]),
        .testTarget(name: "AppCoordinatorTests", dependencies: [
            "AppCoordinator", "ItemIdentity", "ItemEngine", "BartopStore", "Arranger", "Shelf", "Switcher", "AppShell",
        ]),
        .testTarget(name: "BartopStoreTests", dependencies: ["BartopStore", "ItemIdentity"]),
        .testTarget(name: "ArrangerTests", dependencies: ["Arranger", "ItemEngine", "BartopStore", "ItemIdentity"]),
    ],
    swiftLanguageModes: [.v6]
)
