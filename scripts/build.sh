#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: scripts/build.sh [--stage FOLDER | --publish [VERIFIED_STAGE]]' >&2
  exit 2
}
publish=0
verified=
destination=
case "${1:-}" in
  --stage) [[ $# -eq 2 ]] || usage; destination="$2" ;;
  --publish) [[ $# -le 2 ]] || usage; publish=1; destination="$PWD/dist"; verified="${2:-}" ;;
  "") [[ $# -eq 0 ]] || usage ;;
  *) usage ;;
esac
[[ "$(uname -m)" == arm64 ]] || { echo 'Fourier requires an Apple Silicon build host.' >&2; exit 1; }

mkdir -p .build
if [[ -z "$destination" ]]; then
  destination=$(mktemp -d "$PWD/.build/native.XXXXXX")
else
  mkdir -p "$destination"
  destination=$(cd "$destination" && pwd)
fi
app=Fourier.app
archive=Fourier-macOS-arm64.zip
if [[ $publish == 0 && ( -e "$destination/$app" || -e "$destination/$archive" ) ]]; then
  echo "Staging destination already contains a package: $destination" >&2
  exit 1
fi

# Keep accepted bytes unchanged when promoting an already-tested candidate.
scratch=$(mktemp -d "$destination/.fourier-build.XXXXXX")
if [[ -n "$verified" ]]; then
  [[ -d "$verified/$app" && -f "$verified/$archive" ]] || usage
  cp "$verified/$archive" "$scratch/$archive"
  ditto -x -k "$scratch/$archive" "$scratch"
  diff -qr "$verified/$app" "$scratch/$app"
else
  export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
  build_flags=(-c release --disable-sandbox --cache-path "$PWD/.build/spm-cache")
  swift build "${build_flags[@]}" --product Fourier
  swift build "${build_flags[@]}" --product FourierIcon
  bin=$(swift build "${build_flags[@]}" --show-bin-path)

  out="$scratch/$app/Contents"
  mkdir -p "$out/MacOS" "$out/Frameworks" "$out/Resources/docs" "$out/Resources/engine/data" "$out/Resources/licenses"
  cp "$bin/Fourier" "$out/MacOS/"
  cp scripts/Info.plist "$out/"
  "$bin/FourierIcon" tamon.toml "$out/Resources/Fourier.icns"

  clang -O2 -fobjc-arc -mmacosx-version-min=14.0 -dynamiclib -framework AppKit \
    Sources/WindLogin/Window.m -o "$out/Frameworks/FourierWindLogin.dylib"
  codesign --force --sign - --timestamp=none "$out/Frameworks/FourierWindLogin.dylib"
  wind_sdk="/Applications/Wind API.app/Contents"
  if [[ -f "$wind_sdk/header/WAPIWrapperCpp.h" ]]; then
    clang++ -std=c++17 -O2 -fobjc-arc -mmacosx-version-min=14.0 -dynamiclib -framework Foundation \
      -I"$wind_sdk/header" -L"$wind_sdk/Frameworks" "-Wl,-rpath,$wind_sdk/Frameworks" \
      Sources/WindBridge/Bridge.mm -lWAPIWrapperCpp -o "$out/Frameworks/FourierWindBridge.dylib"
    codesign --force --sign - --timestamp=none "$out/Frameworks/FourierWindBridge.dylib"
  else
    echo 'Wind SDK headers unavailable on build host. This package will use the other configured sources.' >&2
  fi
  bash scripts/package-market-curl.sh "$out"

  # Whitelist runtime inputs. Workspaces, development Python, tests and goldens stay on the build host.
  cp tamon.toml "$out/Resources/"
  cp engine/schema.sql "$out/Resources/engine/"
  cp engine/data/*.json "$out/Resources/engine/data/"
  mkdir -p "$out/Resources/engine/data/cases"
  cp engine/data/cases/*.json engine/data/cases/*.csv "$out/Resources/engine/data/cases/"
  cp -R Resources/calendars Resources/market-data "$out/Resources/"
  cp -R docs/methods "$out/Resources/docs/"
  cp -R docs/learn "$out/Resources/"
  cp vendor/chanpy/LICENSE "$out/Resources/licenses/chan.py-LICENSE"
  cp Resources/licenses/* "$out/Resources/licenses/"
  tomlkit="$PWD/.build/checkouts/TOMLKit"
  cp "$tomlkit/LICENSE" "$out/Resources/licenses/TOMLKit-LICENSE"
  toml_header="$tomlkit/Sources/CTOML/Sources/toml.hpp"
  sed -n '/^\/\/ MIT License$/,/^\/\/---/p' "$toml_header" > "$out/Resources/licenses/tomlplusplus-LICENSE"
  sed -n '/Copyright (c).*Bjoern Hoehrmann/p' "$toml_header" >> "$out/Resources/licenses/tomlplusplus-LICENSE"
  test -s "$out/Resources/licenses/tomlplusplus-LICENSE"
  codesign --force --sign - --timestamp=none "$scratch/$app"
  ditto -c -k --keepParent --norsrc --noextattr "$scratch/$app" "$scratch/$archive"
fi
codesign --verify --deep --strict "$scratch/$app"
unzip -tq "$scratch/$archive"
if [[ $publish == 1 ]]; then
  # Retain both previous files together, including a Python fallback when upgrading from 1.2.
  previous=$(mktemp -d "$PWD/.build/prior-release.XXXXXX")
  [[ ! -e "$destination/$app" ]] || mv "$destination/$app" "$previous/$app"
  if [[ -e "$destination/$archive" ]] && ! mv "$destination/$archive" "$previous/$archive"; then
    [[ ! -e "$previous/$app" ]] || mv "$previous/$app" "$destination/$app"
    exit 1
  fi
  echo "Previous release: $previous"
fi
# A failed update leaves the last validated pair available.
restore_previous() {
  if [[ $publish == 1 ]]; then
    [[ ! -e "$previous/$app" ]] || mv "$previous/$app" "$destination/$app"
    [[ ! -e "$previous/$archive" ]] || mv "$previous/$archive" "$destination/$archive"
  fi
}
if ! mv "$scratch/$app" "$destination/$app"; then restore_previous; exit 1; fi
if ! mv "$scratch/$archive" "$destination/$archive"; then
  mv "$destination/$app" "$scratch/$app"
  restore_previous
  exit 1
fi
rmdir "$scratch"
echo "App: $destination/$app"
echo "Zip: $destination/$archive"
