# BarFlow

[![CI](https://github.com/pascal-giessler/BarFlow/actions/workflows/ci.yml/badge.svg)](https://github.com/pascal-giessler/BarFlow/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A menu bar manager for MacBooks with a notch. Menu bar items that don't fit beside the notch move to the **Shelf**, a glass Island that drops out of the notch. **Bartops** keep different Shelf sets, for work, focus or streaming, and switch between them in an instant. The words are defined in [GLOSSARY.md](GLOSSARY.md).

**Website:** https://pascal-giessler.github.io/BarFlow/

## Status

BarFlow is early. It runs daily on macOS 26 Tahoe on Apple silicon. Signed and notarized builds are on the [releases page](https://github.com/pascal-giessler/BarFlow/releases) once the first version is tagged; until then, build it from source. macOS 27 support is planned behind the same engine seam.

- **Permissions.** Accessibility is required, to read menu bar items and move them. Screen Recording is optional, for real snapshots on the Shelf.
- **Private API.** Moving menu bar items on macOS 26 needs private window-server calls, all kept in the `Engine26` module. That is why BarFlow can't be on the Mac App Store, and why a macOS update can break it.
- **Known limits.** macOS only moves a menu bar item with a real ⌘-drag, so the pointer can flicker for a split second when you open an item parked off-screen. [docs/notch-layout-rule.md](docs/notch-layout-rule.md) records what was measured on real hardware.

## Build from source

Requirements: macOS 26, Xcode 26, Apple silicon.

```sh
git clone https://github.com/pascal-giessler/BarFlow.git
cd BarFlow
BARFLOW_UNSIGNED=1 scripts/check.sh   # builds and tests BarFlowKit with the seam rules enforced, then builds the app
open BarFlow.xcodeproj
```

To run your build and keep its permissions across rebuilds, sign it with your own team: create `Config/Local.xcconfig` (gitignored) with

```
DEVELOPMENT_TEAM = <your team ID>
PRODUCT_BUNDLE_IDENTIFIER = <your.bundle.id>
```

macOS ties the Accessibility grant to the team and bundle ID, so an unsigned or ad-hoc build asks for it again after every rebuild.

## Contributing

Bug reports, measurements from other Macs and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Security issues go through [SECURITY.md](SECURITY.md), not public issues.

## Layout

The modules follow [ADR 0001](docs/adr/0001-clean-reimplementation-behind-an-item-engine-seam.md): everything that talks to the operating system sits behind one seam, `ItemEngine`.

| Module | What it owns | May import |
|---|---|---|
| `App/` (app target) | the entry point; starts `AppCoordinator` | AppCoordinator |
| `ItemIdentity` | `ItemKey` (stable item keys), `Placement` | nothing |
| `ItemEngine` | the seam: catalog, moves, `open`, capabilities | ItemIdentity |
| `Engine26` | the macOS 26 engine, the only place for private API | ItemEngine |
| `Engine27` | the macOS 27 engine, interface and constraints only | ItemEngine |
| `BartopStore` | Bartops, the settings file, per-Mac state | ItemIdentity |
| `Arranger` | current layout → Bartop as engine moves (pure) | ItemEngine, BartopStore |
| `ItemImages` | app icons; ScreenCaptureKit captures | ItemEngine |
| `Shelf` | the Island panel | ItemEngine, ItemImages, never an engine or BartopStore |
| `Switcher` | the Bartop switcher and the name pill | BartopStore |
| `AppShell` | hotkeys, event tap, permissions, launch at login, other managers, the shared timer | ItemEngine |
| `SettingsWindow` | the Settings window | BartopStore, AppShell |
| `AppCoordinator` | composes all modules; picks the engine | everything |

All but the App shell live in the local package `Packages/BarFlowKit`. Its target dependencies are the seam rules, and `scripts/check.sh` builds with `--explicit-target-dependency-import-check error`, so an undeclared import fails the build.

No code is copied from Ice or Thaw, which are GPL-3.0. They are references for techniques only.

## License

MIT, see [LICENSE](LICENSE). Not affiliated with Apple. Mac and macOS are trademarks of Apple Inc.
