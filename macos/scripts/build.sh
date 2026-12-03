#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sdk_dir="$project_dir/vendor/sdk"
app_dir="$project_dir/dist/Diktator.app"
build_dir="$project_dir/build"

if [[ ! -f "$sdk_dir/lib/libnemo_speech_asr_c.dylib" ]]; then
    "$project_dir/scripts/fetch-sdk.sh"
fi

rm -rf "$app_dir"
mkdir -p "$build_dir" "$app_dir/Contents/MacOS" "$app_dir/Contents/Frameworks" "$app_dir/Contents/Resources"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
"$project_dir/scripts/make-icon.sh"
cp "$project_dir/Resources/Diktator.icns" "$app_dir/Contents/Resources/Diktator.icns"

clang -std=c11 -O2 -Wall -Wextra -mmacosx-version-min=14.0 \
    -I "$sdk_dir/include" -I "$project_dir/Bridge" \
    -c "$project_dir/Bridge/DiktatorSpeechBridge.c" \
    -o "$build_dir/DiktatorSpeechBridge.o"

swiftc -O -swift-version 5 -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -I "$project_dir/Bridge" \
    "$project_dir"/Sources/Diktator/*.swift \
    "$build_dir/DiktatorSpeechBridge.o" \
    -L "$sdk_dir/lib" -lnemo_speech_asr_c \
    -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
    -o "$app_dir/Contents/MacOS/Diktator"

cp -P "$sdk_dir"/lib/*.dylib "$app_dir/Contents/Frameworks/"
mkdir -p "$app_dir/Contents/Resources/Licenses"
cp -R "$sdk_dir/share/licenses/nemo-speech/." "$app_dir/Contents/Resources/Licenses/"
cp "$project_dir/../LICENSE" "$app_dir/Contents/Resources/Licenses/Diktator-MIT.txt"

find "$app_dir/Contents/Frameworks" -maxdepth 1 -type f -name '*.dylib' -print0 | \
    while IFS= read -r -d '' library; do
        codesign --force --sign - "$library" >/dev/null
    done
codesign --force --sign - "$app_dir" >/dev/null
codesign --verify --deep --strict "$app_dir"

echo "Built $app_dir"
