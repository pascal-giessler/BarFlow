# Clean reimplementation behind an item engine seam

BarFlow is written from scratch rather than forked from Thaw 2 or Ice, which are healthy GPL-3.0 code that already has profiles and a bar below the menu bar. Thaw 2 and Ice are used as references for *techniques* only: the ⌘-drag move, the stretched divider, the item identity rules and the private API names. Those are facts, not copyrighted expression, so no code is copied and BarFlow's license stays open. Everything that controls other apps' menu bar items sits behind one `ItemEngine` seam. A macOS 26 implementation is fully specified. A macOS 27 implementation is specified as an interface plus constraints, because macOS 27 can only show or hide an app's items together, never one at a time. The Shelf, the Bartops and the rest of the app never touch a private API or anything specific to a macOS version.

## Considered Options

- **Fork Thaw 2** (`legacy/thaw-2`): fastest to a working app, but it inherits an `AppState` object that "almost everything reaches through", 578 files, a lineage that only runs on macOS 26, and GPL-3.0. Its structure doesn't fit the engine seam, the Island Shelf or the per-item Bartop model.
- **A hybrid that copies leaf pieces** (CGS shims, tag rules, the XPC helper): it saves little, because the pieces are small, but it would make BarFlow GPL-3.0.
- **The private `MenuBarClientCore` assertion on macOS 27**: ruled out. It traces back to the closed PlatformRuntimeKit, whose author objects to reuse.

## Consequences

- On macOS 26, Shelf items are parked in the notch zone first, where `AXPress` opens their menu in place (70–93 ms, measured on device). The rest are parked off-screen and have to be moved back before each click. `ItemEngine.open` picks the path.
- Choosing the macOS 27 hiding mechanism is a separate, later effort. It plugs in as a second `ItemEngine` implementation without touching the rest of the app.

Decided while planning v1: the build approach, and which macOS versions v1 targets (macOS 26 first, macOS 27 behind the same seam).
