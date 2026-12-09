#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sdk_dir="$project_dir/vendor/sdk"
if [[ ! -f "$sdk_dir/lib/libnemo_speech_asr_c.dylib" ]]; then
    "$project_dir/scripts/fetch-sdk.sh"
fi
mkdir -p "$project_dir/build"
clang -std=c11 -O2 -mmacosx-version-min=14.0 \
    -I "$sdk_dir/include" -I "$project_dir/Bridge" \
    -c "$project_dir/Bridge/DiktatorSpeechBridge.c" \
    -o "$project_dir/build/DiktatorSpeechBridge.o"
swiftc -O -swift-version 5 -parse-as-library \
    -I "$project_dir/Bridge" \
    "$project_dir/Sources/Diktator/AppTypes.swift" \
    "$project_dir/Sources/Diktator/SpeechRuntime.swift" \
    "$project_dir/tests/SmokeFile.swift" \
    "$project_dir/build/DiktatorSpeechBridge.o" \
    -L "$sdk_dir/lib" -lnemo_speech_asr_c \
    -Xlinker -rpath -Xlinker "$sdk_dir/lib" \
    -o "$project_dir/build/SmokeFile"

arguments=("$1" "$2" "$3" "${4:-nemotron}")
if [[ $# -ge 5 ]]; then arguments+=("$5"); fi
DYLD_LIBRARY_PATH="$sdk_dir/lib" sandbox-exec -p '(version 1) (allow default) (deny network*)' \
    "$project_dir/build/SmokeFile" "${arguments[@]}"
