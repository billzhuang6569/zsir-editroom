#!/usr/bin/env bash
# Synthetic inputs only. Default checks use local protocol doubles for both CLIs.
# --pickers asks the installed CLIs for model names. --codex / --claude also send
# three synthetic messages to that service and can use its credits.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46b9-63/zsir-editroom.app}"
MODE="${2:-offline}"
case "$MODE" in
  offline|--pickers|--codex|--claude) ;;
  *) echo "Usage: check-reuse.sh [app [--pickers|--codex|--claude]]" >&2; exit 2 ;;
esac
[[ $# -le 2 ]] || exit 2
codesign --verify --deep --strict "$APP"
BIN="$APP/Contents/MacOS/zsir-editroom"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=480x270:rate=30' \
  -f lavfi -i 'sine=frequency=240:sample_rate=48000' -t 15 -c:v libx264 -preset ultrafast -c:a aac "$OUT/test.mp4"

check_session() {
    local name="$1" expected="$2" language="$3" appearance="$4"
    shift 4
    "$BIN" --selftest --studio-check "$OUT/test.mp4" "$OUT/$name" "$@" \
        -workspaceInspectorWidth 390 -editorLanguage "$language" -magicEnabled YES -appearance "$appearance" \
        2>&1 | tee "$OUT/$name.log"
    grep -Fxq 'SELFTEST background: prohibited activation, no scene, silent renderer' "$OUT/$name.log"
    grep -Fxq "$expected" "$OUT/$name.log"
}

check_session reuse 'REUSABLE MEDIA PASS' zh dark --reuse62
check_session offline 'AGENT MODEL PASS' zh dark --models62
if [[ "$MODE" != offline ]]; then
    check_pickers() {
        local agent="$1"
        shift
        check_session "$agent-zh" 'AGENT PICKER PASS' zh dark --picker62 "$@"
        check_session "$agent-en" 'AGENT PICKER PASS' en light --picker62 "$@"
    }
    if [[ "$MODE" != --claude ]]; then check_pickers codex; fi
    if [[ "$MODE" != --codex ]]; then check_pickers claude --claude62; fi
    case "$MODE" in
        --codex) check_session codex 'AGENT MODEL PASS' zh dark --models62 --codex ;;
        --claude) check_session claude 'AGENT MODEL PASS' zh dark --models62 --claude62 ;;
    esac
fi
if [[ -n "${EDITROOM_REUSE_PROOF:-}" ]]; then
    for dir in "$OUT"/*; do
        [[ -d "$dir" ]] && compgen -G "$dir/*.jpg" >/dev/null || continue
        dst="$EDITROOM_REUSE_PROOF/$(basename "$dir")"
        mkdir -p "$dst"
        cp "$dir"/*.jpg "$dst/"
    done
fi
