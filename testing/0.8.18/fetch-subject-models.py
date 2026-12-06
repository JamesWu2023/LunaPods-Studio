"""Stage the pinned Core ML resources used by the iPhone and segmentation regression."""
import concurrent.futures
import json
from pathlib import Path
import shutil
import sys
import urllib.request

DEST = Path(sys.argv[1])
SAM = "https://huggingface.co/mlboydaisuke/MobileSAM-CoreML/resolve/1a87f0e568226d4bb3f32c0b9d5cdda48408e4c4/"
GROUND = "https://huggingface.co/mlboydaisuke/YOLO-World-V2-S-CoreML/resolve/e6935812e8dc31e560769104cbe6e3af8aedece4/"
KIT = "https://raw.githubusercontent.com/john-rocky/SamKit/a4f7866c0b009628ece6c0c3e72a86ece0405463/"
files = [
    (SAM + "mobile_sam_prompt_encoder_weights.json", "mobile_sam_prompt_encoder_weights.json"),
    (KIT + "models/manifests/grounding/clip_vocab.json", "clip_vocab.json"),
    ("https://raw.githubusercontent.com/ChaoningZhang/MobileSAM/master/LICENSE", "MobileSAM-LICENSE.txt"),
]
for base, names in [(SAM, ["mobile_sam_encoder", "mobile_sam_decoder"]),
                    (GROUND, ["clip_text_encoder", "yoloworld_detector"])]:
    for name in names:
        for part in ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"]:
            path = name + ".mlpackage/" + part
            files.append((base + path, path))

def fetch(item):
    url, rel = item
    target = DEST / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url, timeout=120) as response, target.open("wb") as out:
        shutil.copyfileobj(response, out)
    if not target.stat().st_size:
        raise ValueError("Empty model resource " + rel)
    if target.suffix == ".json":
        json.loads(target.read_text(encoding="utf-8"))

with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
    list(pool.map(fetch, files))
print("Staged MobileSAM, YOLO-World and CLIP resources.")

