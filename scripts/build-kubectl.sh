#!/bin/bash
set -euo pipefail
version=v1.35.3
out=Vendor/kubectl
if [[ -x "$out/kubectl" && -f "$out/.version" && "$(cat "$out/.version")" == "$version" ]]; then
    exit 0
fi
mkdir -p "$out"
stage=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$stage"' EXIT

download() {
    local arch=$1 hash=$2
    curl -fsSL --retry 3 "https://dl.k8s.io/release/$version/bin/darwin/$arch/kubectl" -o "$stage/$arch"
    echo "$hash  $stage/$arch" | shasum -a 256 -c -
}
download arm64 280651239d84bab214ba83403666bf6976a5fa0dbdb41404f26eb6f276d34963
download amd64 2f339b1eae2e1792ec08da281b37afbeee94f70bed6b7398e7efd81ba08f8d37
lipo -create "$stage/arm64" "$stage/amd64" -output "$stage/kubectl"
chmod 755 "$stage/kubectl"
mv "$stage/kubectl" "$out/kubectl"
echo "$version" > "$out/.version"
