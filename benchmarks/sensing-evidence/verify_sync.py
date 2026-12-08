"""Validate a two-mark export with a real iPhone trace and controlled video clocks."""
import argparse
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import cv2
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
EDITOR = ROOT / "outputs/LunaPods-Build48-Diagrams/luna_demo_capture.py"
FPS = 30


def marked_video(path, length, marks):
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"), FPS, (144, 96))
    if not writer.isOpened():
        raise RuntimeError("OpenCV could not create the fixture")
    try:
        for i in range(length):
            writer.write(np.full((96, 144, 3), 240 if i in marks else 30, np.uint8))
    finally:
        writer.release()


def flashes(path, anchors):
    movie = cv2.VideoCapture(str(path))
    found = [[], []]
    try:
        for frame in anchors:
            movie.set(cv2.CAP_PROP_POS_FRAMES, frame - 2)
            for i in range(frame - 2, frame + 3):
                ok, pixels = movie.read()
                if not ok:
                    raise RuntimeError("Cannot read the exported video")
                for j, fraction in enumerate((0.25, 0.75)):
                    if pixels[pixels.shape[0] // 2, round(pixels.shape[1] * fraction)].mean() > 180:
                        found[j].append(i)
    finally:
        movie.release()
    return found


def main(trace_path):
    log = json.loads(trace_path.read_text(encoding="utf-8-sig"))
    a, b = [e for e in log["events"] if e["kind"] == "sync_mark"][:2]
    interval = (b["elapsedMs"] - a["elapsedMs"]) / 1000
    n = round(interval * FPS)
    if not 10 <= n <= FPS * 30:
        raise ValueError("This short fixture expects marks within 30 seconds")
    with TemporaryDirectory(prefix="luna-sync-") as directory:
        root = Path(directory)
        screen, ext = root / "screen.mp4", root / "external.mp4"
        marked_video(screen, n + 48, {18, 18 + n})
        marked_video(ext, n + 43, {10, 10 + n})
        base = [sys.executable, "-B", str(EDITOR), "align", str(screen), str(ext)]
        first = ["--trace", str(trace_path), "--mark-number", str(a["values"]["number"]),
                 "--screen-mark", str(18 / FPS), "--hardware-mark", str(10 / FPS)]
        check = ["--check-mark", str(b["values"]["number"]), str((18 + n) / FPS)]
        result = root / "joined.mp4"
        subprocess.run(base + [str(result)] + first + check + [str((10 + n) / FPS)],
                       check=True, capture_output=True)
        report = json.loads(result.with_suffix(".sync.json").read_text(encoding="utf8"))
        assert report["alignmentStatus"] == "second_mark_checked"
        assert report["alignmentCheck"]["maxPairwiseIntervalDifferenceMs"] < 1000 / FPS
        joined = flashes(result, [10, 10 + n])
        assert all(len(panel) == 2 for panel in joined)
        assert joined == [[10, 10 + n], [10, 10 + n]]
        reverse_file = root / "reverse.mp4"
        reverse = [sys.executable, "-B", str(EDITOR), "align", str(ext), str(screen), str(reverse_file)]
        subprocess.run(reverse + ["--screen-mark", str(10 / FPS), "--hardware-mark", str(18 / FPS)],
                       check=True, capture_output=True)
        assert flashes(reverse_file, [10, 10 + n]) == joined
        checks = {
            "external_plus_four_frames": first + check + [str((14 + n) / FPS)],
            "reused_anchor": first + ["--check-mark", str(a["values"]["number"]),
                                      str((18 + n) / FPS), str((10 + n) / FPS)],
            "anchor_outside_media": ["--screen-mark", "999", "--hardware-mark", "999"],
        }
        errors = {}
        for name, options in checks.items():
            dest = root / (name + ".mp4")
            proc = subprocess.run(base + [str(dest)] + options, capture_output=True, text=True)
            assert proc.returncode and not dest.exists() and not dest.with_suffix(".sync.json").exists()
            errors[name] = proc.stderr.strip()
        print(json.dumps(dict(trace_build=log.get("build"), trace_interval_s=interval,
                              measured=report["alignmentCheck"], detected_frames_left_right=joined,
                              rejected=errors), indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    main(parser.parse_args().trace)
