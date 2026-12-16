# Contributing to BarFlow

Thanks for helping. BarFlow moves other apps' menu bar items with private window-server calls, so the bar for changes is evidence: what you measured, on which Mac, and a test that pins it.

## Before you start

- Read [GLOSSARY.md](GLOSSARY.md). Shelf, Bartop, Hidden and Menu bar have exact meanings, and issues and code use them that way.
- For anything bigger than a small fix, open an issue first, so we agree on the approach before you spend time on it.
- The module boundaries in the [README](README.md#layout) are enforced by the build. `Shelf` never imports an engine, and only `Engine26` may use private API.

## Workflow

1. Fork, then branch from `main`.
2. Write the test first. Engine behaviour is tested against recorded menu bar layouts in `Packages/BarFlowKit/Tests/Engine26Tests`. A bug seen on a real Mac becomes a replay test there.
3. Run `BARFLOW_UNSIGNED=1 scripts/check.sh`. It must end with `check: ok`.
4. Open a pull request. Say what changed, why, and how you verified it on a real Mac if it touches moves, the notch or the Shelf.

## Reporting a bug

Use the bug report form. The most useful attachments are:

- your Mac model and macOS version,
- what you did and what you saw, with the time it happened,
- BarFlow's log around that time:

```sh
log show --last 10m --style compact --predicate 'subsystem == "io.extrain.BarFlow"' > barflow.log
```

The log lists your menu bar items by app. Look it over before you attach it.

## Code style

- Swift 6 with strict concurrency. No new warnings.
- Comments say why, not what. A measured fact gets its date and the Mac it was measured on.
- No code from Ice, Thaw or other GPL projects. Techniques and API names are fine; copied code isn't.

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
