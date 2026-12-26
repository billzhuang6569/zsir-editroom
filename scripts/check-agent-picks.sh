#!/usr/bin/env bash
# No foreground windows or speaker output. Only --codex uses the signed-in CLI.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46c-68/zsir-editroom.app}"
if [[ $# -gt 0 ]]; then shift; fi
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --codex ) ]]; then
    echo "Usage: check-agent-picks.sh [app [--codex]]" >&2
    exit 2
fi
BIN="$APP/Contents/MacOS/zsir-editroom"
codesign --verify --deep --strict "$APP"
cmp "$ROOT/Editroom/Resources/AgentConversation.html" "$APP/Contents/Resources/AgentConversation.html"
for name in SKILL.md interview.md studio.md selection-v1.schema.json; do
    cmp "$ROOT/Editroom/Resources/zsir-edit-master/$name" "$APP/Contents/Resources/zsir-edit-master/$name"
done
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -nostdin -loglevel error -f lavfi -i 'testsrc2=size=320x180:rate=30:duration=35' \
    -f lavfi -i 'sine=frequency=220:sample_rate=48000' -t 35 -c:v libx264 -preset ultrafast -c:a aac "$OUT/fixture.mp4"
check() {
    local name="$1"
    shift
    local target="${EDITROOM_TEST_PICKS:-$OUT}/$name"
    mkdir -p "$target"
    "$BIN" --selftest --agent-picks "$OUT/fixture.mp4" "$target" -magicEnabled YES -workspaceLibraryWidth 300 \
        "$@" 2>&1 | tee "$OUT/$name.log"
    grep -qx 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/$name.log"
    grep -qx 'AGENT PICKS PASS' "$OUT/$name.log"
}
check offline -editorLanguage zh
check cards -editorLanguage zh -appearance dark -workspaceInspectorWidth 384 --agent-ui
check compact -editorLanguage en -appearance light -workspaceInspectorWidth 320 -AppleShowScrollBars Always --agent-ui
for layout in cards compact; do
    for action in 'first agent drop' 'dragging the same card again' 'after clearing the timeline' 'historical answer after a follow-up'; do
        grep -Fxq "46B pass $action uses the original frames with captions" "$OUT/$layout.log"
    done
    grep -Fxq '46B pass undo removes exactly the repeated insert' "$OUT/$layout.log"
done
if [[ "${1:-}" == --codex ]]; then
    check followup -editorLanguage zh --codex --followup68
    check codex -editorLanguage zh --codex
    grep -q 'the live Markdown table renders below the original native clip list' "$OUT/codex.log"
    grep -q 'selection, summary and filtering use the same live Codex process and thread' "$OUT/codex.log"
    grep -q 'AGENT real CLI refine .*present_segments' "$OUT/codex.log"
fi
