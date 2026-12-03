#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app_dir="$project_dir/dist/Diktator.app"
archive="$project_dir/dist/Diktator-macOS-arm64.zip"

if [[ ! -x "$app_dir/Contents/MacOS/Diktator" ]]; then
    echo "Build the app with scripts/build.sh first" >&2
    exit 1
fi

codesign --verify --deep --strict "$app_dir"
ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$archive"
(cd "$project_dir/dist" && shasum -a 256 "$(basename "$archive")" > SHA256SUMS)
echo "Packaged $archive"
