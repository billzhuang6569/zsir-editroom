#!/usr/bin/env bash
# Run against a packaged Dev build. Only synthetic local media is used.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT_DIR/build/mac-dev-v46b9-63/zsir-editroom.app}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -v error -nostdin -f lavfi -i 'testsrc2=s=320x180:r=25' -f lavfi \
  -i 'sine=frequency=220:sample_rate=48000' -t 12 -c:v libx264 -preset ultrafast -c:a aac "$OUT/interview.mp4"
"$APP/Contents/MacOS/zsir-editroom" --selftest --content-check "$OUT/interview.mp4" "${@:2}" 2>&1 | tee "$OUT/check.log"
grep -q "CONTENT pass other timeline's presets survive undo" "$OUT/check.log"
if [[ " $* " == *" --content-window "* ]]; then
  grep -q "CONTENT pass native drop undo" "$OUT/check.log"
elif [[ " $* " != *" --interactive "* ]]; then
  grep -qx "SELFTEST background: prohibited activation, no scene, silent renderer" "$OUT/check.log"
  grep -qx "CONTENT pass floating actions stay with a visible continuation of the selection" "$OUT/check.log"
  grep -qx "CONTENT pass toolbar follows the selected line when the clip card changes the viewport" "$OUT/check.log"
  grep -qx "CONTENT pass continued selection toolbar aligns above the visible line after scrolling" "$OUT/check.log"
  grep -qx "CONTENT pass pending edit survives a detached caption table" "$OUT/check.log"
  grep -qx "CONTENT pass attached caption editor focuses the requested occurrence" "$OUT/check.log"
  grep -qx "CONTENT pass scrolling beyond the entire quote hides floating actions without losing it" "$OUT/check.log"
  grep -qx "CONTENT pass whole cart inserts in the reordered sequence with distinct A/V pairs" "$OUT/check.log"
  grep -qx "CONTENT pass caption editor takes input at the matched block" "$OUT/check.log"
  grep -qx "CONTENT pass dragging at the upper edge restores the original order" "$OUT/check.log"
  for result in 'native source text drag carries the corresponding caption on A2' \
      'fully unavailable shelf cannot insert stale footage' 'remove unavailable keeps good items in order' \
      'undo clear restores the full list'; do
      grep -Fxq "CONTENT pass $result" "$OUT/check.log"
  done
  for result in 'Return starts a new content paragraph without editing subtitles or footage' \
      'reopen preserves layout and original word times' 'Backspace joins the new paragraph' \
      'Shift-Return wraps a styled word without an extra timestamp' \
      'search across a line break keeps the media interval' 'keypad Enter can split inside a recognition token' \
      'timeline Return leaves the source document and captions intact' \
      'dragging across a manual paragraph preserves the original audio, video and captions' \
      'local undo preserves source breaks made on a sibling timeline'; do
      grep -Fxq "CONTENT pass $result" "$OUT/check.log"
  done
  grep -qx "CONTENT CARD PASS" "$OUT/check.log"
fi
