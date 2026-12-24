#!/usr/bin/env bash
# Run the eleven existing Swift self-tests without opening an editor, invoking
# a model, contacting an ASR provider, or requiring an installed NLE.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

run_editroom_case() {
    local name="$1"
    shift
    swiftc -parse-as-library -swift-version 5 "$@" "scripts/$name-selftest.swift" -o "$out/$name"
    "$out/$name"
}

# The production transcript and punctuation helpers share files with the
# AVFoundation runtime and editor. Compile the exact type declarations, never
# copies in the source tree or stubs with different time/word behaviour.
{
    echo 'import Foundation'
    # Only the persisted identity fields are needed, not the media hashing runtime.
    sed -n '/^struct TranscriptSource: /,/^    static func identify/{ /^    static func identify/!p; }' Editroom/Engine/TranscriptArchive.swift
    echo '}'
    sed -n '/^struct Transcript: /,/^}/p' Editroom/Engine/Transcripts.swift
    sed -n '/^enum CaptionText {/,/^}/p' Editroom/Model/Captions.swift
} > "$out/Words.swift"
grep -q '^struct Transcript: ' "$out/Words.swift"
grep -q '^enum CaptionText {' "$out/Words.swift"
run_editroom_case doubao-asr Editroom/ASR/DoubaoASRModels.swift "$out/Words.swift"
run_editroom_case breath-cut Editroom/Editing/BreathCutPlanner.swift
run_editroom_case media-frame-request Editroom/MediaUnderstanding/FrameRequest.swift
run_editroom_case multicam-sync Editroom/MediaUnderstanding/MulticamSyncPlanner.swift
run_editroom_case feishu-highlight Editroom/MCP/FeishuHighlightPlan.swift
run_editroom_case handoff-contract Editroom/Handoff/ZsirHandoffContract.swift
run_editroom_case nle-readback Editroom/Handoff/{ZsirHandoffContract,ZsirNLEReadback}.swift Editroom/Model/ZsirSidecar.swift
run_editroom_case subtitle-export Editroom/Subtitle/ZsirSubtitleExport.swift
run_editroom_case subtitle-render Editroom/Subtitle/*.swift "$out/Words.swift"
run_editroom_case zsir-sidecar Editroom/Model/ZsirSidecar.swift
run_editroom_case zsir-adapter Editroom/Model/{ZsirSidecar,ZsirProjectAdapter}.swift
