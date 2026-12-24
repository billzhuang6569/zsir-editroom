#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46c-65/zsir-editroom.app}"
codesign --verify --deep --strict "$APP"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=480x270:rate=30' \
  -f lavfi -i 'sine=frequency=240:sample_rate=48000' -t 15 -c:v libx264 -preset ultrafast -c:a aac "$OUT/test.mp4"
"$APP/Contents/MacOS/zsir-editroom" --selftest --studio-check "$OUT/test.mp4" "$OUT/proof" --transcript64 \
  -workspaceInspectorWidth 390 -editorLanguage zh -magicEnabled YES -appearance dark 2>&1 |tee "$OUT/check.log"
grep -qx 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/check.log"
grep -qx 'TRANSCRIPT 64 PASS' "$OUT/check.log"
