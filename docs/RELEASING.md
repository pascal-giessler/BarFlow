# Releasing BarFlow

Use Xcode on an Apple Silicon Mac with the Developer ID Application certificate and its private key installed. The release team is `WV6F8CZ546` and the bundle ID is `io.extrain.BarFlow`. Keep both stable across updates so macOS can recognize the installed copy.

## Build and preview

1. Set `MARKETING_VERSION` in `Config/Base.xcconfig` and increase `CURRENT_PROJECT_VERSION` for every published build.
2. Run `./scripts/check.sh` and the [idle soak](#idle-soak).
3. From the repository root, preview the commands with the same environment you intend to use for the build. The preview creates no files and needs no credentials.

   ```sh
   ./scripts/release/release.sh --dry-run
   ./scripts/release/release.sh
   ```

Each run prints the paths under `build/releases/run.*/` for the verified Developer ID export in `export/BarFlow.app`, the update archive `BarFlow-<version>-<build>.zip` and the installer `BarFlow-<version>-<build>.dmg`. The DMG contains BarFlow and an Applications link. Its signature uses the exported app's leaf certificate.

With both variables below unset, this produces signed local builds with updates disabled. The script prints which steps it skips. It never publishes files.

## Notarization for distribution

Save credentials once on the release Mac using [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

```sh
export BARFLOW_NOTARY_PROFILE=BarFlow-notary
xcrun notarytool store-credentials "$BARFLOW_NOTARY_PROFILE"
```

Export the same variable for each distribution build. The script submits `submission.zip` to Apple, waits for acceptance and staples and validates the app. It then builds the versioned zip and DMG from that app, signs the DMG and submits, staples and validates the DMG separately. Publish only the versioned files. Without credentials both notarization steps are skipped and Gatekeeper may block the download.

## Sparkle updates

Leave `BARFLOW_APPCAST_URL` unset until a public HTTPS host is ready. The script uses the shell variable for the embedded feed URL, overriding any local Xcode setting. The EdDSA private key already exists in the release Mac's login Keychain under `io.extrain.BarFlow`. Keep a secure backup. Its public key is in `Config/Base.xcconfig`.

For an update, use a stable feed URL ending in the XML filename. Keep previous update zips, release notes and XML together in the local appcast directory (default `build/appcast`).

```sh
export BARFLOW_NOTARY_PROFILE=BarFlow-notary
export BARFLOW_APPCAST_URL=https://updates.example.org/barflow/appcast.xml
./scripts/release/release.sh --dry-run --appcast-dir "/path/to/BarFlow updates"
./scripts/release/release.sh --appcast-dir "/path/to/BarFlow updates"
```

The script stages the versioned zip and runs Sparkle's `generate_appcast --account io.extrain.BarFlow` from Xcode's resolved package or `PATH`. It checks for an EdDSA signature on that zip's enclosure. If generation fails after staging, correct the Keychain entry or directory contents and rerun the printed generator command on the same folder.

Check the build number, HTTPS zip URL and `sparkle:edSignature` in the XML. Upload the exact versioned zip and any new deltas and release notes beside the feed. Publish the DMG for direct downloads and the XML last. See [Publishing Sparkle updates](https://sparkle-project.org/documentation/publishing/).

## Idle soak

With BarFlow already running and the Shelf closed, run once with no watched items and separately with watched items and Screen Recording granted.

```sh
./scripts/soak.sh --duration 24h --output build/idle.csv
./scripts/soak.sh --duration 24h --watched --output build/watched.csv
```

The script samples every minute. Use `--pid PID` to select a specific process. The idle budget requires mean CPU below 0.1% of one core (0.5% with watching), memory below 80 MB and no growth over 24 hours. Review idle wakeups for near-zero activity and investigate any sustained memory increase. The energy column uses the macOS `top` POWER score as a proxy. There is no separate numeric energy limit. Use Instruments for the interactive latency and animation checks.

## Releasing from GitHub Actions

Pushing a tag such as `v0.1.0` runs `.github/workflows/release.yml`:
1. It tests.
2. It runs `scripts/release/release.sh` with notarization.
3. It publishes a GitHub release with the versioned DMG and zip, plus `BarFlow.dmg` and `BarFlow.zip` under stable names.

The website's download button follows the newest release.

The workflow reads five secrets from the `release` environment, so pull requests and other workflows never see them.

| Secret | What it holds |
|---|---|
| `DEVELOPER_ID_CERTIFICATE_P12` | The Developer ID Application certificate and its private key, exported from Keychain Access as `.p12`, base64-encoded |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | The password chosen when exporting the `.p12` |
| `NOTARY_API_KEY_P8` | An App Store Connect API key (role Developer) as the downloaded `.p8` file, base64-encoded |
| `NOTARY_API_KEY_ID` | That key's ID |
| `NOTARY_API_ISSUER_ID` | The issuer ID shown above the key list in App Store Connect |

Set them once from a terminal. `gh` prompts for each value, so nothing lands in the shell history.

```sh
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERTIFICATE_P12 --env release
gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD --env release
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set NOTARY_API_KEY_P8 --env release
gh secret set NOTARY_API_KEY_ID --env release
gh secret set NOTARY_API_ISSUER_ID --env release
```

Delete the exported `.p12` and `.p8` files afterwards. To release, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Config/Base.xcconfig`, commit, and push a matching tag:

```sh
git tag v0.1.0 && git push origin v0.1.0
```
