#!/usr/bin/env bash
# Default and --matrix are offline. Live modes use only synthetic lines unless
# a separate, explicitly supplied transcript is provided alongside --codex.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46c-72/Tan Cut.app}"
if [[ $# -gt 0 ]]; then shift; fi
seconds=90
if [[ $# -eq 3 && "$1" == --codex && "$2" == --test-transcript && -f "$3" ]]; then
    seconds=480
elif [[ $# -gt 1 || ( $# -eq 1 && "$1" != --codex && "$1" != --consent-live && "$1" != --harness-live && "$1" != --matrix ) ]]; then
    echo "Usage: check-agent-dialog.sh [app [--matrix | --consent-live | --harness-live | --codex [--test-transcript <authorized.json>]]]" >&2
    exit 2
fi
codesign --verify --deep --strict "$APP"
BIN="$APP/Contents/MacOS/tancut"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -nostdin -loglevel error -f lavfi -i "color=c=black:size=160x90:rate=30:duration=$seconds" \
    -f lavfi -i 'anullsrc=channel_layout=stereo:sample_rate=48000' -t "$seconds" -c:v libx264 -preset ultrafast -c:a aac "$OUT/test.mp4"
"$BIN" --selftest --agent-dialog "$OUT/test.mp4" -editorLanguage zh -magicEnabled YES "$@" 2>&1 | tee "$OUT/check.log"
grep -qx 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/check.log"
grep -qx 'AGENT DIALOG PASS' "$OUT/check.log"
