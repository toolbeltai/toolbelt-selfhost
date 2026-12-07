#!/usr/bin/env bash
# What the offline bundle carries beside images and models (run by ../lib/offline-bundle.sh, online):
#   - the track fusion example at a pinned commit (track-fusion-demo.tar.gz)
#   - a numpy wheel for its generator (Python 3.12 on x86-64 Linux: Ubuntu 24.04's python3)
#   bundle-extras.sh <out-dir>
set -euo pipefail
OUT="${1:?usage: bundle-extras.sh <out-dir>}"
FUSION_COMMIT=b4b0a518f84680b7ec5a2ce7449e0a452cdccc18
NUMPY=2.5.5
mkdir -p "$OUT/extras"
curl -fsSL -o "$OUT/extras/track-fusion-demo.tar.gz" "https://github.com/toolbeltai/track-fusion-demo/archive/${FUSION_COMMIT}.tar.gz"
url="$(curl -fsSL "https://pypi.org/pypi/numpy/${NUMPY}/json" | python3 -c '
import json, sys
for f in json.load(sys.stdin)["urls"]:
    n = f["filename"]
    if "cp312-cp312-manylinux" in n and n.endswith("x86_64.whl") and "musl" not in n:
        print(f["url"]); break')"
[ -n "$url" ] || { echo "!! no numpy ${NUMPY} wheel for cp312 x86-64 Linux"; exit 1; }
curl -fsSL -o "$OUT/extras/$(basename "$url")" "$url"
echo "   extras: track-fusion-demo @ ${FUSION_COMMIT:0:7}, $(basename "$url")"
