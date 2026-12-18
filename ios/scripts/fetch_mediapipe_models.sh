#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
DEST="TeleportationCam/Resources/Models"
mkdir -p "$DEST"

declare -A MODELS=(
  ["hand_landmarker.task"]="https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task"
  ["face_landmarker.task"]="https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task"
  ["selfie_segmenter.tflite"]="https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_segmenter_landscape/float16/1/selfie_segmenter_landscape.tflite"
)
declare -A CHECKSUMS=(
  ["hand_landmarker.task"]="fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1"
  ["face_landmarker.task"]="64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff"
  ["selfie_segmenter.tflite"]="490e9ea734313e0de10fa0cd9e3c6133e36ea4db2b7a49bde9ef019f72796b8e"
)

for name in "${!MODELS[@]}"; do
  target="$DEST/$name"
  curl -fsSL "${MODELS[$name]}" -o "$target.tmp"
  actual="$(shasum -a 256 "$target.tmp" | awk '{print $1}')"
  if [[ "$actual" != "${CHECKSUMS[$name]}" ]]; then
    rm -f "$target.tmp"
    echo "Checksum mismatch for $name" >&2
    exit 1
  fi
  mv "$target.tmp" "$target"
  echo "Verified $name"
done