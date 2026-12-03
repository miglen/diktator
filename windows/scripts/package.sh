#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sdk_dir="$project_dir/vendor/sdk/nemo-speech-0.3.1-windows-x86_64-cpu"
dist_dir="$project_dir/dist"
release_name="Diktator-Windows-x64"
release_dir="$dist_dir/$release_name"

if [[ ! -d "$sdk_dir/bin" ]]; then
  "$project_dir/scripts/fetch-sdk.sh"
fi

mkdir -p "$dist_dir"
rm -rf "$release_dir" "$dist_dir/$release_name.zip"
dotnet publish "$project_dir/Diktator.Windows.csproj" \
  --configuration Release \
  --runtime win-x64 \
  --self-contained true \
  -p:PublishReadyToRun=false \
  -p:DebugType=none \
  --output "$release_dir"

# The C ASR shim imports speechlm even for ASR models; include its full native
# dependency set so a clean Windows machine can load it without the SDK installed.
cp "$sdk_dir"/bin/*.dll "$release_dir/"
mkdir -p "$release_dir/Licenses"
cp -R "$sdk_dir/share/licenses/nemo-speech" "$release_dir/Licenses/NeMo-Speech"
cp "$project_dir/Resources/Licenses/NAudio-MIT.txt" "$release_dir/Licenses/NAudio-MIT.txt"
cp "$project_dir/../LICENSE" "$release_dir/Licenses/Diktator-MIT.txt"
cp "$project_dir/../README.md" "$release_dir/README.md"

(cd "$dist_dir" && zip -q -r "$release_name.zip" "$release_name")
(cd "$dist_dir" && shasum -a 256 "$release_name.zip" > SHA256SUMS)
echo "Packaged $dist_dir/$release_name.zip"
