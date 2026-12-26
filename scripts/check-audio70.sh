#!/usr/bin/env bash
set -euo pipefail
app="${1:?Supply path to Tan Cut.app}"
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
ffmpeg -nostdin -loglevel error -f lavfi -i 'color=c=black:size=320x180:rate=30:duration=24' \
    -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=24' \
    -f lavfi -i 'sine=frequency=880:sample_rate=48000:duration=24' \
    -map 0:v -map 1:a -map 2:a -metadata:s:a:0 language=eng -metadata:s:a:1 language=zho \
    -c:v libx264 -preset ultrafast -c:a aac -t 24 "$tmp/two.mp4"
export EDITROOM_TEST_AUDIO_CACHE="$tmp"
"$app/Contents/MacOS/tancut" --selftest --audio70 "$tmp/two.mp4" -editorLanguage zh
