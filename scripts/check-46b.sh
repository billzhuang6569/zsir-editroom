#!/usr/bin/env bash
# Default: disposable local projects, no credentials. Tests invoking Codex need
# --codex or --matrix. Real media comparison is opt-in and always runs separately.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/mac-dev-v46b9-63/zsir-editroom.app"
if [[ $# -gt 0 && "${1:-}" != --* ]]; then APP="$1"; shift; fi
BIN="$APP/Contents/MacOS/zsir-editroom"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/46b-studio.XXXXXX")"
ROUNDS=0
THEMES=0
SOURCE=""
KEEP=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --codex) ROUNDS=1 ;;
        --matrix) ROUNDS=3 ;;
        --themes) THEMES=1 ;;
        --keep) KEEP=1 ;;
        --samples) shift; SOURCE="$1" ;;
        *) echo "Usage: check-46b.sh [APP] [--codex|--matrix] [--themes] [--samples LOCAL_DIR] [--keep]" >&2; exit 2 ;;
    esac
    shift
done
echo "46B output $OUT"
trap 'code=$?; if [[ "$KEEP" = 0 && "$code" = 0 ]]; then rm -rf "$OUT"; fi' EXIT
test -x "$BIN"
codesign --verify --deep --strict "$APP"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" = "63"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "1.3.20-dev.46b9"
cmp "$ROOT/Editroom/Resources/ContentEditor.html" "$APP/Contents/Resources/ContentEditor.html"
cmp "$ROOT/Editroom/Resources/AgentConversation.html" "$APP/Contents/Resources/AgentConversation.html"
cmp "$ROOT/WebContent/AffectUI-LICENSE.txt" "$APP/Contents/Resources/Notices/AffectUI-LICENSE.txt"
cmp "$ROOT/WebContent/AI-Elements-LICENSE.txt" "$APP/Contents/Resources/Notices/AI-Elements-LICENSE.txt"
cmp "$ROOT/Editroom/Resources/Base.mp4" "$APP/Contents/Resources/Base.mp4"
for name in SKILL.md interview.md studio.md selection-v1.schema.json; do
    cmp "$ROOT/Editroom/Resources/zsir-edit-master/$name" "$APP/Contents/Resources/zsir-edit-master/$name"
done
for utility in ffmpeg ffprobe python3; do command -v "$utility" >/dev/null; done
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=640x360:rate=30' -f lavfi -i 'sine=frequency=220:sample_rate=48000' \
    -t 60 -c:v libx264 -preset ultrafast -c:a aac "$OUT/fixture.mp4"

# Reproduce the two missing frames at the end of an H.264 file with preroll.
# Compare the complete sequence to a second decoder, also for VFR and edits.
for profile in ordinary reordered variable; do
    case "$profile" in
        ordinary) enc=(-bf 0) ;;
        reordered) enc=(-bf 3 -b_strategy 0) ;;
        variable) enc=(-vf 'select=not(eq(mod(n\,5)\,1))' -fps_mode vfr -bf 2 -b_strategy 0) ;;
    esac
    ffmpeg -v error -nostdin -f lavfi -i 'testsrc2=size=320x180:rate=30:duration=6' \
        -c:v libx264 -pix_fmt yuv420p -g 60 -threads 2 "${enc[@]}" -movflags +faststart "$OUT/$profile.mp4"
done
ffmpeg -nostdin -v error -ss 0.500 -i "$OUT/reordered.mp4" -t 4 -c copy "$OUT/cut.mp4"
ffmpeg -nostdin -v error -itsoffset 0.600 -i "$OUT/reordered.mp4" -c copy "$OUT/delay.mp4"
for profile in ordinary reordered variable cut delay; do
    ffprobe -v error -select_streams v:0 -show_entries frame=best_effort_timestamp_time \
        -of json "$OUT/$profile.mp4" >"$OUT/$profile.json"
done

verify_studio() {
    local name="$1" source="$2"
    shift 2
    "$BIN" --selftest --studio-check "$OUT/$source.mp4" "$OUT/$name" \
        -workspaceInspectorWidth 384 -workspaceLibraryWidth 384 -magicEnabled YES "$@" > "$OUT/$name.log" 2>&1 || {
        tail -20 "$OUT/$name.log" >&2; return 1
    }
    grep -qx 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/$name.log"
    grep -qx '46B STUDIO PASS' "$OUT/$name.log" || { tail -15 "$OUT/$name.log" >&2; return 1; }
    printf '%s  ' "$name"
    grep -c '^46B pass ' "$OUT/$name.log"
    grep -E '^46B (sample|120 switches|list initial|CLI)' "$OUT/$name.log" || :
}

verify_studio native fixture --source-cases46 "$OUT" --ui46 --workbench46 --audition46 --pointer46 --export46 -editorLanguage zh -appearance dark
for shape in Three Portrait Square; do
    python3 "$ROOT/scripts/verify-46b-delivery.py" "$OUT/native/$shape.captions"
done
if [[ "$THEMES" = 1 ]]; then
    for theme in dark light grey amber auto; do
        for language in zh en; do
            verify_studio "$theme-$language" fixture --ui46 --workbench46 -editorLanguage "$language" \
                -appearance "$theme" -AppleShowScrollBars Always
        done
    done
fi
if [[ -n "$SOURCE" ]]; then
    verify_studio fixed fixture --samples46 "$SOURCE"
    verify_studio offline fixture --samples46 "$SOURCE" --voice46 -speechLanguage zh-CN
fi
if (( ROUNDS > 0 )); then
    # Synthesized speech only. No user interview, project path or reference script is sent.
    say -v Tingting -r 280 -o "$OUT/opening.aiff" '这次只谈成本。'
    say -v Tingting -r 270 -o "$OUT/first.aiff" '只有成本下降，才能增长百分之三点五。'
    say -v Tingting -r 270 -o "$OUT/middle.aiff" '开头要保留。'
    say -v Tingting -r 270 -o "$OUT/second.aiff" '只有成本下降，才可能增长百分之三点五。'
    ffmpeg -nostdin -loglevel error -i "$OUT/fixture.mp4" -i "$OUT/opening.aiff" -i "$OUT/first.aiff" -i "$OUT/middle.aiff" -i "$OUT/second.aiff" -filter_complex '[1:a]adelay=300:all=1[a];[2:a]adelay=4000:all=1[b];[3:a]adelay=10000:all=1[c];[4:a]adelay=14000:all=1[d];[a][b][c][d]amix=inputs=4:normalize=0,apad=whole_dur=60[s]' -map 0:v -map '[s]' -c:v copy -ar 48000 -c:a aac -t 60 "$OUT/bilingual.mp4"
    for ((i=1;i<=ROUNDS;i++)); do
        verify_studio "codex-$i" bilingual --assistant46 --journey46 --codex46 --review46 -editorLanguage zh
        for name in cut rephrase reverse reference stop; do grep -qx "PASS $name" "$OUT/codex-$i/journey.log"; done
    done
fi
echo "46B suite completed"
