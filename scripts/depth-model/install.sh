#!/bin/bash
# Installs the on-device depth model Develop's Lens Blur uses for photos that carry no depth map of
# their own (Photon works without it: portrait photos bring theirs, and the panel says what's missing).
#
#   scripts/depth-model/install.sh             download, check, install
#   scripts/depth-model/install.sh --keep DIR  keep the .mlpackage in DIR
#
# What it downloads (50 MB, from Apple's page on Hugging Face, each file checked against a SHA-256):
#   Depth Anything V2 Small, half precision, converted to Core ML by Apple (Apache-2.0)
#   https://huggingface.co/apple/coreml-depth-anything-v2-small
#   Lihe Yang et al., "Depth Anything V2" (github.com/DepthAnything/Depth-Anything-V2).
#   Only the Small model has a licence that allows any use: Base, Large and Giant are CC-BY-NC-4.0.
#
# There's nothing to convert. `photon-cli install-depth-model` compiles it into
# ~/Library/Application Support/Photon/Models (PHOTON_MODELS_DIR moves it). The model is not part of
# Photon's repository.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
KEEP=""
if [[ "${1:-}" == "--keep" ]]; then KEEP="${2:?--keep needs a folder}"; fi

NAME="DepthAnythingV2SmallF16.mlpackage"
BASE="https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/main/$NAME"
MODEL_SHA="44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"
WEIGHTS_SHA="fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"

CLI="${PHOTON_CLI:-}"
if [[ -z "$CLI" ]]; then
  for c in "$ROOT/.build/release/photon-cli" "$ROOT/.build/debug/photon-cli" "$(command -v photon-cli || true)"; do
    if [[ -n "$c" && -x "$c" ]]; then CLI="$c"; break; fi
  done
fi
[[ -n "$CLI" ]] || { echo "Build photon-cli first (swift build), or set PHOTON_CLI." >&2; exit 1; }

WORK="$(mktemp -d -t photon-depth-model)"
trap 'rm -rf "$WORK"' EXIT
P="$WORK/$NAME"
mkdir -p "$P/Data/com.apple.CoreML/weights"

echo "Downloading Depth Anything V2 Small (50 MB)…"
get() { curl -fL --progress-bar -o "$P/$1" "$BASE/$1"; }
check() { [[ "$(shasum -a 256 "$P/$1" | cut -d' ' -f1)" == "$2" ]] || { echo "Checksum mismatch for $1" >&2; exit 1; }; }
get Manifest.json
get Data/com.apple.CoreML/model.mlmodel
get Data/com.apple.CoreML/weights/weight.bin
check Data/com.apple.CoreML/model.mlmodel "$MODEL_SHA"
check Data/com.apple.CoreML/weights/weight.bin "$WEIGHTS_SHA"

echo "Installing…"
"$CLI" install-depth-model "$P" --name "Depth Anything V2 Small"
if [[ -n "$KEEP" ]]; then mkdir -p "$KEEP" && cp -R "$P" "$KEEP/" && echo "Kept the package in $KEEP"; fi
