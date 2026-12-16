#!/bin/zsh
# Builds and tests BarFlowKit with the seam rules enforced: a target that imports another target without
# declaring it a dependency (e.g. Shelf importing Engine26) fails the build. Then builds the app.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd Packages/BarFlowKit && swift build --explicit-target-dependency-import-check error && swift test --explicit-target-dependency-import-check error)
# Without a signing identity (CI, or a clone without Config/Local.xcconfig), set BARFLOW_UNSIGNED=1.
signing=()
[[ -n "${BARFLOW_UNSIGNED:-}" ]] && signing=(CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
xcodebuild -project BarFlow.xcodeproj -scheme BarFlow -configuration Debug -derivedDataPath build -quiet build "${signing[@]}"
echo "check: ok"
