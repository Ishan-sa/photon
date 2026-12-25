#!/bin/bash
# Installs the on-device model People tells faces apart with (Photon works without it, by Apple Vision's
# general comparison of pictures, which goes by hair, light and clothes as much as by the face).
#
#   scripts/face-model/install.sh             download, convert, install
#   scripts/face-model/install.sh --keep DIR  keep the converted .mlpackage in DIR
#
# What it downloads (39 MB, from OpenCV Zoo on GitHub, checked against the SHA-256 published there):
#   SFace, face_recognition_sface_2021dec.onnx (Apache-2.0)
#   https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface
#   Yaoyao Zhong et al., "SFace: Sigmoid-Constrained Hypersphere Loss for Robust Face Recognition".
#
# It makes a Python virtual environment in a temporary folder (torch 2.7 and coremltools 9; needs `uv` or a
# Python 3.10-3.12), converts the model with sface_coreml.py, which only reads the file as data and checks that
# the result answers as the original does, then runs `photon-cli install-face-model`, which compiles it into
# ~/Library/Application Support/Photon/Models (PHOTON_MODELS_DIR moves it). The model is not part of Photon's
# repository.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
KEEP=""
if [[ "${1:-}" == "--keep" ]]; then KEEP="${2:?--keep needs a folder}"; fi

URL="https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx"
SHA="0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"

CLI="${PHOTON_CLI:-}"
if [[ -z "$CLI" ]]; then
  for c in "$ROOT/.build/release/photon-cli" "$ROOT/.build/debug/photon-cli" "$(command -v photon-cli || true)"; do
    if [[ -n "$c" && -x "$c" ]]; then CLI="$c"; break; fi
  done
fi
[[ -n "$CLI" ]] || { echo "Build photon-cli first (swift build), or set PHOTON_CLI." >&2; exit 1; }

WORK="$(mktemp -d -t photon-face-model)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/download" "$WORK/out"

echo "Downloading SFace (39 MB)…"
curl -fL --progress-bar -o "$WORK/download/sface.onnx" "$URL"
[[ "$(shasum -a 256 "$WORK/download/sface.onnx" | cut -d' ' -f1)" == "$SHA" ]] || { echo "Checksum mismatch for SFace" >&2; exit 1; }

echo "Setting up Python (torch, coremltools)…"
if command -v uv >/dev/null; then
  uv venv -q --python 3.12 "$WORK/venv"
  VIRTUAL_ENV="$WORK/venv" uv pip install -q "torch==2.7.0" "coremltools==9.0" numpy pillow
else
  PY=""
  for p in python3.12 python3.11 python3.10; do command -v $p >/dev/null && { PY=$p; break; }; done
  [[ -n "$PY" ]] || { echo "Needs uv, or Python 3.10–3.12 (torch has no wheels for newer ones yet)." >&2; exit 1; }
  "$PY" -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install -q "torch==2.7.0" "coremltools==9.0" numpy pillow
fi

echo "Converting to Core ML…"
"$WORK/venv/bin/python" -I "$HERE/sface_coreml.py" "$WORK/download/sface.onnx" "$WORK/out/SFace.mlpackage"

echo "Installing…"
"$CLI" install-face-model "$WORK/out/SFace.mlpackage"
if [[ -n "$KEEP" ]]; then mkdir -p "$KEEP" && cp -R "$WORK/out/SFace.mlpackage" "$KEEP/" && echo "Kept the package in $KEEP"; fi
