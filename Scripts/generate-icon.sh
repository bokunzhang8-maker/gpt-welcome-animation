#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
output="$1"
scratch="$2"
mkdir -p "$scratch/AppIcon.iconset" "$scratch/module-cache"
/usr/bin/xcrun swiftc -O -module-cache-path "$scratch/module-cache" \
  "$repo_root/Sources/Artwork.swift" "$repo_root/Scripts/IconGenerator/main.swift" \
  -o "$scratch/generate-icon"
"$scratch/generate-icon" "$scratch/AppIcon.iconset"
/usr/bin/iconutil -c icns "$scratch/AppIcon.iconset" -o "$output"
