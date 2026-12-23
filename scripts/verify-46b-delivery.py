#!/usr/bin/env python3
"""Independent readback for the disposable three-track export in StudioDeliveryTests."""
import json
import re
import subprocess
import sys
from pathlib import Path


def require(value, reason):
    if not value:
        raise SystemExit("Invalid caption export: " + reason)


def verify(folder):
    data = json.loads((folder / "captions.json").read_text())
    require(data["schema"] == "zsir.subtitle-overlay.v2" and data["frames"] == 75, "manifest")
    tracks = data["tracks"]
    require(len(tracks) == 3, "track count")
    expected = ["我们今天做剪辑", "Independent line", "Today we’re editing."]
    ass = (folder / "captions.ass").read_text()
    dialogue = [s for s in ass.splitlines() if s.startswith("Dialogue: ")]
    require(len(dialogue) == len(tracks) == len(list(folder.glob("*.srt"))), "stream count")
    positions = []
    for j, track in enumerate(tracks):
        key = track["label"]
        cues = track["manifest"]["cues"]
        require(len(cues) == 1 and cues[0]["text"] == expected[j], key + " words")
        require([cues[0][field + "Milliseconds"] for field in ("start", "end")] == [300, 2030], key + " timing")
        content = (folder / (key + ".srt")).read_text(encoding="utf-8-sig").strip().splitlines()
        require(content == ["1", "00:00:00,300 --> 00:00:02,030", expected[j]], key + " SRT")
        require("Style: " + key + "," in ass and dialogue[j].endswith(expected[j]), key + " ASS")
        require("0:00:00.30,0:00:02.03," + key + "," in dialogue[j], key + " ASS timing")
        point = re.search(r"\\pos\(([0-9]+),([0-9]+)\)", dialogue[j])
        require(point, key + " position")
        positions.append(int(point[2]))
    require(sorted(set(positions)) == positions, "track order")
    require(len(set(positions)) == 3, "stack overlap")
    movie = str(folder / "captions.mov")
    meta = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-of", "json", "-show_streams", movie]))
    require(len(meta["streams"]) == 1, "no audio")
    video = meta["streams"][0]
    require(video["codec_tag_string"] == "ap4h" and video["pix_fmt"].startswith("yuva"), "ProRes 4444 alpha")
    shape = folder.stem
    width, height = {"Three": (640, 360), "Portrait": (360, 640), "Square": (480, 480)}[shape]
    require(video["width"] == width and video["height"] == height, "dimensions")
    require(video["r_frame_rate"] == "30000/1001" and abs(float(video["duration"]) - 2.5025) < 0.00001, "duration")
    pixels = subprocess.check_output(["ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-i", movie,
                                      "-vf", "alphaextract,format=gray", "-f", "rawvideo", "-"])
    size = width * height
    require(len(pixels) == 75 * size, "decoded frames")
    nonzero = [i for i in range(75) if max(pixels[i * size:(i + 1) * size]) > 32]
    require(nonzero == list(range(9, 61)), "first/last visible frame")
    still = pixels[30 * size:31 * size]
    for y in positions:
        require(max(still[width*(y-6):width*(y+6)]) > 128, "missing caption at ASS position")
    burn = folder.with_name(shape + "-burn.mp4")
    burned = subprocess.check_output(["ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-i", str(burn),
                                      "-map", "0:v", "-pix_fmt", "gray", "-fps_mode", "passthrough", "-f", "rawvideo", "-"])
    require(len(burned) == 75 * size, f"burned frame count {len(burned)/size}")
    displayed = [i for i in range(75) if max(burned[i * size:(i + 1) * size]) > 90]
    require(displayed == nonzero, f"burned frames {displayed}")
    visible = burned[30 * size:31 * size]
    for y in positions:
        require(max(visible[width*(y-6):width*(y+6)]) > 90, "missing burned text near expected position")
    bright = [i for i, level in enumerate(visible) if level > 90]
    overlap = sum(still[i] > 50 for i in bright) / max(len(bright), 1)
    require(overlap >= 0.98, f"burned text outside alpha {overlap:.3f}")
    print(f"PASS {shape} 3 SRT + ASS + manifest + ap4h + MP4, 75 frames, visible 9…60, alignment {overlap:.3f}")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
