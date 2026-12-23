#!/usr/bin/env bash
# All inputs are synthetic. Only --codex allows the local Codex service to see the synthetic prompts.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46b9-63/zsir-editroom.app}"
if [[ $# -gt 0 ]]; then shift; fi
if [[ $# -eq 1 && "$1" == --codex ]]; then set -- --live-views61
elif [[ $# -gt 0 ]]; then echo "Usage: check-inline-workspace.sh [app [--codex]]" >&2;exit 2;fi
codesign --verify --deep --strict "$APP"
BIN="$APP/Contents/MacOS/zsir-editroom"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=480x270:rate=30' \
  -f lavfi -i 'sine=frequency=240:sample_rate=48000' -t 15 -c:v libx264 -preset ultrafast -c:a aac "$OUT/test.mp4"
"$BIN" --selftest --studio-check "$OUT/test.mp4" "$OUT/proof" --views61 \
  -workspaceInspectorWidth 390 -editorLanguage zh -magicEnabled YES -appearance dark \
  "$@" 2>&1 |tee "$OUT/check.log"
grep -qx 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/check.log"
grep -qx 'INLINE WORKSPACE PASS' "$OUT/check.log"
if [[ $# -eq 1 ]]; then grep -qx 'LIVE VIEWS PASS' "$OUT/check.log"; fi
if [[ -n "${EDITROOM_VIEW_PROOF:-}" ]]; then
    mkdir -p "$EDITROOM_VIEW_PROOF"
    cp "$OUT/proof"/*.jpg "$EDITROOM_VIEW_PROOF/"
fi
