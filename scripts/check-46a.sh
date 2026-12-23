#!/usr/bin/env bash
# All fixtures are disposable local files. Only --a0 and --codex use the user's logged-in Codex.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46b9-63/zsir-editroom.app}"
if [[ $# -gt 0 ]]; then shift; fi
BIN="$APP/Contents/MacOS/zsir-editroom"
FFMPEG="$APP/Contents/MacOS/ffmpeg"
if ! command -v ffmpeg >/dev/null; then
  echo "The fixture generator needs a local ffmpeg with lavfi and libx264." >&2
  exit 2
fi
if [[ ! -x "$BIN" || ! -x "$FFMPEG" ]]; then
  echo "Usage: bash scripts/check-46a.sh /path/to/zsir-editroom.app [--a0|--codex] [--ten]" >&2
  exit 2
fi
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "1.3.20-dev.46b9" ]]
[[ -s "$APP/Contents/Resources/AppIcon.icns" && -s "$APP/Contents/Resources/Notices/FFmpeg-LGPL.md" ]]
cmp "$ROOT/docs/agent-first/selection-v1.schema.json" "$APP/Contents/Resources/zsir-edit-master/selection-v1.schema.json"
for name in SKILL.md interview.md studio.md selection-v1.schema.json; do
  cmp "$ROOT/Editroom/Resources/zsir-edit-master/$name" "$APP/Contents/Resources/zsir-edit-master/$name"
done
# No network, no writes to any real project or registration.
ffmpeg -nostdin -loglevel error -f lavfi -i 'testsrc2=size=320x180:rate=30:duration=12' \
  -f lavfi -i 'sine=frequency=220:sample_rate=48000' -t 12 -c:v libx264 -preset ultrafast -c:a aac "$OUT/fixture.mp4"
"$BIN" --selftest --interview-check --revision-cases "$ROOT/docs/agent-first/revision-cases.json" \
   --ledger "$OUT/fixture.mp4" --faults "$OUT/fixture.mp4" --bridge "$OUT/fixture.mp4" --flow "$OUT/fixture.mp4" --monitor 2>&1 | tee "$OUT/core.log"
for gate in "complete answer after a long question" "long answer chooses breath" "review only a disconnected clause" "panel and test launches preserve" "remove middle and restore exact edit" "S5 external remove" "caption lookup without opening media" "loading media blocks playback" "media became available" "R1 choices only" "D10 nonzero" "D11 real concurrent" "D18 replay after two hundred" "native monitor"; do
  grep -q "$gate" "$OUT/core.log"
done
"$BIN" --selftest --v41-check
"$BIN" --selftest --toolbar-check
bash "$ROOT/scripts/check-content.sh" "$APP"
TEN=()
if [[ " $* " == *" --ten "* ]]; then TEN+=(--ten); fi
if [[ " $* " == *" --a0 "* ]]; then
  "$BIN" --selftest --interview-check --a0 "${TEN[@]+"${TEN[@]}"}" 2>&1 | tee "$OUT/a0.log"
  expected=2
  if (( ${#TEN[@]} )); then expected=10; fi
  grep -Eq "^46A PASS A0 [0-9]+/$expected$" "$OUT/a0.log"
fi
if [[ " $* " == *" --codex "* ]]; then
  # Give the player real Mandarin speech in addition to the synthetic, fixed transcript.
  say -v Tingting -r 300 -o "$OUT/a.aiff" '这次只谈成本。'
  say -v Tingting -r 300 -o "$OUT/b.aiff" '只有成本下降，才能降价百分之十。'
  say -v Tingting -r 300 -o "$OUT/c.aiff" '开头要不变。'
  say -v Tingting -r 300 -o "$OUT/d.aiff" '只有成本下降，才可以降价百分之十。'
  ffmpeg -nostdin -loglevel error -i "$OUT/fixture.mp4" -i "$OUT/a.aiff" -i "$OUT/b.aiff" -i "$OUT/c.aiff" -i "$OUT/d.aiff" \
    -filter_complex '[1:a]atempo=0.78,adelay=300:all=1[a];[2:a]atempo=0.815,adelay=2000:all=1[b];[3:a]atempo=0.60,adelay=5100:all=1[c];[4:a]atempo=1.08,adelay=7000:all=1[d];[a][b][c][d]amix=inputs=4:normalize=0,apad=whole_dur=12[s]' \
    -map 0:v -map '[s]' -c:v copy -ar 48000 -c:a aac -t 12 "$OUT/spoken.mp4"
  ffmpeg -nostdin -v error -xerror -i "$OUT/spoken.mp4" -map 0:a:0 -f null -
  "$BIN" --selftest --interview-check --flow "$OUT/spoken.mp4" "${TEN[@]+"${TEN[@]}"}" 2>&1 | tee "$OUT/e1.log"
  expected=1
  if (( ${#TEN[@]} )); then expected=10; fi
  grep -Eq "^E1 first-pass [0-9]+/$expected$" "$OUT/e1.log"
fi
echo "46A suite completed"
