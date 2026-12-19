#!/bin/bash
#
# Verifies ProjectCreatorService, empty-project persistence in PreferencesStore,
# and ProjectGroup.mostRecentActivity sorting (zero third-party dependencies).
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
OUT="${TMPDIR:-/tmp}/picode-project-creation-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

mkdir -p "$OUT"
SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift' | sort)

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/project-creation-test" \
  Tools/SmokeTest/ProjectCreationTest.swift \
  "${SOURCES[@]}"

"$OUT/project-creation-test"
