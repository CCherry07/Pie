#!/bin/bash
#
# Zero-dependency smoke test for Settings Expansion services:
# - PreferencesStore Appearance & Git persistence + Typography/SyntaxTheme cache isolation
# - PiMCPService config loading, live JSON decoding, argv builder, atomic policy patch
# - PiSkillsService frontmatter parsing, multi-root discovery, create/import, symlink guard
# - PiPluginService list output parsing
# - GitStatusService environment info & local identity read/write
#
#   ./Tools/SmokeTest/run-settings-expansion.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
TMP="${TMPDIR:-/tmp}"
OUT="${TMP%/}/picode-settings-expansion-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-settings-expansion" \
  Tools/SmokeTest/SettingsExpansionTest.swift "$APP/App/PaletteCommand.swift" $SOURCES

exec "$OUT/picode-settings-expansion" "$@"
