#!/usr/bin/env bash
set -euo pipefail

OBS_TAG="${OBS_TAG:-33.0.3}"
VENDOR_DIR="$(cd "$(dirname "$0")/.." && pwd)/vendor/obs-studio"

if [[ -f "$VENDOR_DIR/libobs/obs-module.h" && -f "$VENDOR_DIR/plugins/obs-filters/rnnoise/src/denoise.c" ]]; then
  echo "vendor/obs-studio already present."
else
  echo "Fetching sparse OBS Studio ($OBS_TAG) headers + RNNoise sources..."
  rm -rf "$VENDOR_DIR"
  mkdir -p "$(dirname "$VENDOR_DIR")"
  git clone --depth 1 --branch "$OBS_TAG" --filter=blob:none --sparse \
    https://github.com/obsproject/obs-studio.git "$VENDOR_DIR"
  git -C "$VENDOR_DIR" sparse-checkout set libobs frontend/api plugins/obs-filters/rnnoise
fi

if ! command -v brew >/dev/null 2>&1 || [[ ! -d /opt/homebrew/include/simde && ! -d /usr/local/include/simde ]]; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing simde via Homebrew..."
    brew install simde
  else
    echo "Warning: simde headers not found; install simde (brew install simde) before building."
  fi
fi

echo "Dependencies ready."
