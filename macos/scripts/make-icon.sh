#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
iconset_dir="$project_dir/build/Diktator.iconset"
source_icon="$project_dir/../assets/Diktator.png"
if [[ ! -f "$source_icon" ]]; then
    echo "Missing shared icon at $source_icon" >&2
    exit 1
fi
mkdir -p "$iconset_dir"
sips -z 1024 1024 "$source_icon" --out "$iconset_dir/icon_512x512@2x.png" >/dev/null

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$iconset_dir/icon_512x512@2x.png" \
        --out "$iconset_dir/icon_${size}x${size}.png" >/dev/null
    doubled=$((size * 2))
    sips -z "$doubled" "$doubled" "$iconset_dir/icon_512x512@2x.png" \
        --out "$iconset_dir/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$iconset_dir" -o "$project_dir/Resources/Diktator.icns"
echo "Created $project_dir/Resources/Diktator.icns"
