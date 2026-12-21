#!/bin/bash
# Installs the on-device models Photo ▸ Enhance… uses (Photon works without them: Raw Details needs
# none; Denoise and Super Resolution say how to get them).
#
#   scripts/enhance-models/install.sh            download, convert, install
#   scripts/enhance-models/install.sh --keep DIR keep the converted .mlpackage files in DIR
#
# What it downloads (each from its authors' own GitHub release, checked against a SHA-256):
#   Denoise           SCUNet, scunet_color_real_psnr.pth (72 MB, Apache-2.0)
#                     https://github.com/cszn/KAIR/releases/download/v1.0/scunet_color_real_psnr.pth
#                     Kai Zhang et al., "Practical Blind Image Denoising via Swin-Conv-UNet and Data
#                     Synthesis" (github.com/cszn/SCUNet). Trained for real camera noise.
#   Super Resolution  SwinIR-S x2, 002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2.pth (17 MB, Apache-2.0)
#                     https://github.com/JingyunLiang/SwinIR/releases/download/v0.0/002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2.pth
#                     Jingyun Liang et al., "SwinIR: Image Restoration Using Swin Transformer".
#
# It makes a Python virtual environment in a temporary folder (torch 2.7 and coremltools 9; needs
# `uv` or a Python 3.10–3.12), converts the weights to Core ML with scunet_coreml.py and
# swinir_coreml.py (the networks rewritten for Core ML; the weights are only read, with
# torch.load(weights_only=True)), then runs `photon-cli install-enhance-models`, which compiles them
# into ~/Library/Application Support/Photon/Models (PHOTON_MODELS_DIR moves it). The models are not
# part of Photon's repository.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
KEEP=""
if [[ "${1:-}" == "--keep" ]]; then KEEP="${2:?--keep needs a folder}"; fi

SCUNET_URL="https://github.com/cszn/KAIR/releases/download/v1.0/scunet_color_real_psnr.pth"
SCUNET_SHA="fa78899ba2caec9d235a900e91d96c689da71c42029230c2028b00f09f809c2e"
SWINIR_URL="https://github.com/JingyunLiang/SwinIR/releases/download/v0.0/002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2.pth"
SWINIR_SHA="193b229909ca89cd8b55de9c9e7fce146ae759d59dfcd78d8feb9dd1d6fa0fd7"

CLI="${PHOTON_CLI:-}"
if [[ -z "$CLI" ]]; then
  for c in "$ROOT/.build/release/photon-cli" "$ROOT/.build/debug/photon-cli" "$(command -v photon-cli || true)"; do
    if [[ -n "$c" && -x "$c" ]]; then CLI="$c"; break; fi
  done
fi
[[ -n "$CLI" ]] || { echo "Build photon-cli first (swift build), or set PHOTON_CLI." >&2; exit 1; }

WORK="$(mktemp -d -t photon-enhance-models)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/download-scunet" "$WORK/download-swinir" "$WORK/out"

echo "Downloading the weights…"
curl -fL --progress-bar -o "$WORK/download-scunet/scunet_color_real_psnr.pth" "$SCUNET_URL"
curl -fL --progress-bar -o "$WORK/download-swinir/swinir_s_x2.pth" "$SWINIR_URL"
check() { [[ "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$2" ]] || { echo "Checksum mismatch for $1" >&2; exit 1; }; }
check "$WORK/download-scunet/scunet_color_real_psnr.pth" "$SCUNET_SHA"
check "$WORK/download-swinir/swinir_s_x2.pth" "$SWINIR_SHA"

echo "Setting up Python (torch, coremltools)…"
if command -v uv >/dev/null; then
  uv venv -q --python 3.12 "$WORK/venv"
  VIRTUAL_ENV="$WORK/venv" uv pip install -q "torch==2.7.0" "coremltools==9.0" numpy
else
  PY=""
  for p in python3.12 python3.11 python3.10; do command -v $p >/dev/null && { PY=$p; break; }; done
  [[ -n "$PY" ]] || { echo "Needs uv, or Python 3.10–3.12 (torch has no wheels for newer ones yet)." >&2; exit 1; }
  "$PY" -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install -q "torch==2.7.0" "coremltools==9.0" numpy
fi

echo "Converting to Core ML…"
"$WORK/venv/bin/python" -I "$HERE/scunet_coreml.py" "$WORK/download-scunet/scunet_color_real_psnr.pth" "$WORK/out/SCUNet-Denoise-512.mlpackage" 512
"$WORK/venv/bin/python" -I "$HERE/swinir_coreml.py" "$WORK/download-swinir/swinir_s_x2.pth" "$WORK/out/SwinIR-S-x2-256.mlpackage" 256

echo "Installing…"
"$CLI" install-enhance-models "$WORK/out"
if [[ -n "$KEEP" ]]; then mkdir -p "$KEEP" && cp -R "$WORK/out/"*.mlpackage "$KEEP/" && echo "Kept the packages in $KEEP"; fi
