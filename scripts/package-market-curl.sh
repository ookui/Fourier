#!/bin/bash
set -euo pipefail
out="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
cache="$root/.build/curl-impersonate-2.3.0"
archive="$cache/arm64-macos.tar.gz"
mkdir -p "$cache" "$out/Frameworks" "$out/Resources/licenses/curl-impersonate"
if [[ ! -f "$archive" ]]; then
  curl -fsSL --retry 2 'https://github.com/lexiforest/curl-impersonate/releases/download/v2.3.0/libcurl-impersonate-v2.3.0.arm64-macos.tar.gz' -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "7bee77efd2917c606647397d75d6b218e3bcd1234adf8bfbf28e2a7bd9cec8b4  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$cache"
cp "$cache/libcurl-impersonate.4.8.0.dylib" "$out/Frameworks/libcurl-impersonate.dylib"
cp "$cache"/LICENSE* "$out/Resources/licenses/curl-impersonate/"
codesign --force --sign - --timestamp=none "$out/Frameworks/libcurl-impersonate.dylib"
