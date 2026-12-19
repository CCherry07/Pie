#!/bin/bash
#
# PiCode end-to-end RPC smoke test.
#
# Compiles the Foundation-only half of the app (Models, Harness, Services, Shared)
# with MockOpenAIServer.swift and RPCSmokeTest.swift, creates an isolated temp
# PI_AGENT_DIR, and exercises read-only RPC, streaming prompts, steer/follow_up,
# abort, compaction, fork, and switch_session (v4 valid / legacy v3 rejected).
#
#   ./Tools/SmokeTest/run.sh
#   PI_TEST_BINARY=/path/to/pi ./Tools/SmokeTest/run.sh
#
# Zero API credits are spent and the user's real ~/.pi/agent is untouched.
set -euo pipefail

cd "$(dirname "$0")/../.."
APP="$PWD/PiCode"
OUT="${TMPDIR:-/tmp}/picode-smoke-test"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
AGENT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/picode-smoke-agent.XXXXXX")"
trap 'rm -rf "$AGENT_DIR"' EXIT

export PI_AGENT_DIR="$AGENT_DIR"

mkdir -p "$OUT"
# shellcheck disable=SC2046
SOURCES=$(find "$APP/Models" "$APP/Harness" "$APP/Services" "$APP/Shared" -name '*.swift')

swiftc -Onone -g -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6 \
  -o "$OUT/picode-smoke" \
  Tools/SmokeTest/MockOpenAIServer.swift \
  Tools/SmokeTest/RPCSmokeTest.swift \
  $SOURCES

"$OUT/picode-smoke"
