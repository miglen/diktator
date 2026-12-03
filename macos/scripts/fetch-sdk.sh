#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor_dir="$project_dir/vendor"
sdk_dir="$vendor_dir/sdk"
archive_root="nemo-speech-0.3.1-macos-aarch64-metal"
expected_sha256="97f776f7dfb2c17c591105b1fab5125908ce7ac235d8d34fe0193e47595df326"
url="https://github.com/NVIDIA/NeMo-Speech.cpp/releases/download/v0.3.1/$archive_root.tar.gz"

if [[ -f "$sdk_dir/lib/libnemo_speech_asr_c.dylib" &&
      -f "$sdk_dir/include/nemo_speech/asr.h" &&
      -f "$sdk_dir/share/licenses/nemo-speech/LICENSE" ]]; then
    echo "NeMo-Speech.cpp macOS SDK is already installed."
    exit 0
fi
if [[ -e "$sdk_dir" || -L "$sdk_dir" ]]; then
    echo "Incomplete SDK at $sdk_dir; remove it and retry." >&2
    exit 1
fi

command -v curl >/dev/null || { echo "curl is required to fetch the SDK." >&2; exit 1; }
command -v tar >/dev/null || { echo "tar is required to extract the SDK." >&2; exit 1; }
mkdir -p "$vendor_dir"
tmp_dir="$(mktemp -d "$vendor_dir/.sdk-fetch.XXXXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
archive="$tmp_dir/$archive_root.tar.gz"

echo "Downloading NeMo-Speech.cpp v0.3.1 macOS SDK…"
curl --fail --location --proto '=https' --proto-redir '=https' \
    --retry 3 --silent --show-error --output "$archive" "$url"
if command -v shasum >/dev/null; then
    actual_sha256="$(shasum -a 256 "$archive" | awk '{print $1}')"
elif command -v sha256sum >/dev/null; then
    actual_sha256="$(sha256sum "$archive" | awk '{print $1}')"
else
    echo "shasum or sha256sum is required to verify the SDK." >&2
    exit 1
fi
if [[ "$actual_sha256" != "$expected_sha256" ]]; then
    echo "SDK checksum mismatch; refusing to extract." >&2
    exit 1
fi

tar -tzf "$archive" >/dev/null
while IFS= read -r entry; do
    if [[ "$entry" != "$archive_root" && "$entry" != "$archive_root/" &&
          "$entry" != "$archive_root/"* ]] ||
       [[ "$entry" == *"/../"* || "$entry" == *"/.." || "$entry" == *'\'* ]]; then
        echo "Unexpected path in SDK archive: $entry" >&2
        exit 1
    fi
done < <(tar -tzf "$archive")

tar -xzf "$archive" -C "$tmp_dir"
extracted="$tmp_dir/$archive_root"
if [[ ! -f "$extracted/lib/libnemo_speech_asr_c.dylib" ||
      ! -f "$extracted/include/nemo_speech/asr.h" ||
      ! -f "$extracted/share/licenses/nemo-speech/LICENSE" ]]; then
    echo "SDK archive is missing required files." >&2
    exit 1
fi
mv "$extracted" "$sdk_dir"
echo "Installed verified macOS SDK at $sdk_dir"
