#!/bin/bash
#
# Verifies AppLanguage, AppLocalization, L10n, PreferencesStore language sync,
# and optional compiled `.app` bundle Localizable.loctable lookup.
#
#   ./Tools/SmokeTest/run-localization.sh
#   ./Tools/SmokeTest/run-localization.sh --bundle /path/to/Pie.app
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-localization-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-localization" \
  Tools/SmokeTest/LocalizationTest.swift "$APP/App/PaletteCommand.swift" $SOURCES

exec "$OUT/picode-localization" "$@"
