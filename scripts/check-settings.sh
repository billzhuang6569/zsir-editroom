#!/usr/bin/env bash
# Render all panes offscreen. Dummy credentials go into a disposable directory.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/mac-dev-v46c-68/zsir-editroom.app}"
OUT="${2:-$(mktemp -d "${TMPDIR:-/tmp}/settings66.XXXXXX")}"
codesign --verify --deep --strict "$APP"
python3 "$ROOT/scripts/design-system.py" --check
for mode in dark:zh light:en; do
    "$APP/Contents/MacOS/zsir-editroom" --selftest --studio-check /dev/null "$OUT/${mode%:*}" --settings66 \
        -editorLanguage "${mode#*:}" -appearance "${mode%:*}"
    for pane in general speech speech-saved shortcuts magic updates; do
        test -s "$OUT/${mode%:*}/$pane.jpg"
    done
done
echo "PASS — settings snapshots in $OUT"
