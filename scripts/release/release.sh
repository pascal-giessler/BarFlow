#!/bin/zsh
set -euo pipefail

die() { print -ru2 -- "$*"; exit 1; }
usage='Usage: scripts/release/release.sh [--dry-run] [--appcast-dir FOLDER]'
dry_run=0
root=${0:A:h:h:h}
appcast_dir="$root/build/appcast"
while (( $# )); do
    case "$1" in
        --dry-run) dry_run=1 ;;
        --appcast-dir)
            (( $# >= 2 )) && [[ -n "$2" && "$2" != --* ]] || die "$usage"
            appcast_dir=${2:a}
            shift ;;
        -h|--help) print -r -- "$usage"; exit 0 ;;
        *) die "$usage" ;;
    esac
    shift
done

# Command substitutions capture stdout. Keep the plan visible on stderr.
run() {
    printf '%q ' "$@" >&2
    printf '\n' >&2
    if (( ! dry_run )); then "$@"; fi
}

# Some later commands use values produced by earlier ones. Preview with labels.
capture() {
    local preview=$1
    shift
    run "$@" || return $?
    if (( dry_run )); then print -r -- "$preview"; fi
}

notarize() {
    local receipt decision
    receipt=$(capture '' xcrun notarytool submit "$1" --keychain-profile "$BARFLOW_NOTARY_PROFILE" --wait --output-format plist)
    decision=$(capture Accepted plutil -extract status raw - <<< "$receipt")
    [[ "$decision" == Accepted ]] || die "Notarization failed for $1. Apple returned $receipt"
}

derived="$root/build"
releases="$derived/releases"
run mkdir -p "$releases"
work=$(capture "$releases/<run>" mktemp -d "$releases/run.XXXXXX")
archive="$work/BarFlow.xcarchive"
app="$work/export/BarFlow.app"
info="$app/Contents/Info.plist"
stage="$work/image"

# Keep the exported app and the release plan in sync even with local Xcode overrides.
feed_url=${BARFLOW_APPCAST_URL:-}
settings=("BARFLOW_APPCAST_URL=$feed_url")
if (( ${+BARFLOW_SPARKLE_PUBLIC_KEY} )); then settings+=("BARFLOW_SPARKLE_PUBLIC_KEY=$BARFLOW_SPARKLE_PUBLIC_KEY"); fi

run xcodebuild -project "$root/BarFlow.xcodeproj" -scheme BarFlow -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$derived" -archivePath "$archive" \
    CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Developer ID Application' "${settings[@]}" archive
run xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
    -exportOptionsPlist "$root/scripts/release/ExportOptions.plist"
run codesign --verify --deep --strict "$app"

version=$(capture '<version>' plutil -extract CFBundleShortVersionString raw "$info")
build_number=$(capture '<build>' plutil -extract CFBundleVersion raw "$info")
name="BarFlow-$version-$build_number"
zip="$work/$name.zip"
dmg="$work/$name.dmg"

if [[ -n "${BARFLOW_NOTARY_PROFILE:-}" ]]; then
    # Apple accepts the app inside a zip. Build the distributable zip after stapling.
    run ditto -c -k --sequesterRsrc --keepParent "$app" "$work/submission.zip"
    notarize "$work/submission.zip"
    run xcrun stapler staple "$app"
    run xcrun stapler validate "$app"
else
    print -ru2 -- 'Skipping notarization and stapling for the app and DMG. BARFLOW_NOTARY_PROFILE is unset.'
fi
run ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

run mkdir "$stage"
run ditto "$app" "$stage/BarFlow.app"
run ln -s /Applications "$stage/Applications"
run hdiutil create -volname BarFlow -srcfolder "$stage" -fs APFS -format UDZO "$dmg"

# Use the exact Developer ID certificate selected at export, even on a multi-team Mac.
run codesign -d --extract-certificates="$work/cert" "$app"
checksum=$(capture '<certificate-sha1>' shasum -a 1 "$work/cert0")
run codesign --sign "${checksum%% *}" --timestamp "$dmg"
run codesign --verify --strict "$dmg"
if [[ -n "${BARFLOW_NOTARY_PROFILE:-}" ]]; then
    notarize "$dmg"
    run xcrun stapler staple "$dmg"
    run xcrun stapler validate "$dmg"
fi
print -rl -- "App: $app" "Zip: $zip" "DMG: $dmg"

if [[ -z "$feed_url" ]]; then
    print -ru2 -- 'Skipping Sparkle appcast. BARFLOW_APPCAST_URL is unset.'
    exit 0
fi

generator="$derived/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
if [[ ! -x "$generator" ]]; then generator=${commands[generate_appcast]:-$generator}; fi
(( dry_run )) || [[ -x "$generator" ]] || die 'Missing Sparkle generate_appcast in the resolved package or PATH.'
embedded_url=$(capture "$feed_url" plutil -extract SUFeedURL raw "$info")
public_key=$(capture '<public-key>' plutil -extract SUPublicEDKey raw "$info")
[[ "$embedded_url" == "$feed_url" && -n "$public_key" ]] || die 'Check SUFeedURL and SUPublicEDKey in the exported app.'
[[ ! -e "$appcast_dir/$name.zip" ]] || die "Build already staged at $appcast_dir/$name.zip"
run mkdir -p "$appcast_dir"
run cp -n "$zip" "$appcast_dir/$name.zip"
run "$generator" --account io.extrain.BarFlow "$appcast_dir"

# A missing Keychain entry can be a warning. Never report success for an unsigned update.
feed="$appcast_dir/${feed_url:t}"
signed=$(capture true xmllint --xpath \
    "boolean(//enclosure[contains(@url, '/$name.zip') and @*[local-name()='edSignature' and string-length(.) > 0]])" "$feed")
[[ "$signed" == true ]] || die "Missing Sparkle EdDSA signature for $name.zip in $feed"
print -r -- "Appcast: $feed"
