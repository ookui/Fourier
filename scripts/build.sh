#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD/.build/runtime-download"
py="$base/python/bin/python3.12"
mkdir -p "$base" dist
if [[ ! -x "$py" ]]; then
  url='https://github.com/astral-sh/python-build-standalone/releases/download/20261201/cpython-3.12.16%2B20261201-aarch64-apple-darwin-install_only_stripped.tar.gz'
  curl -fL --retry 2 "$url" -o "$base/python.tar.gz"
  echo "36a3944fac60849b70a557f7b3ae6bbe71ffd8776a903b836e9517067de83f65  $base/python.tar.gz" | shasum -a 256 -c -
  tar -xzf "$base/python.tar.gz" -C "$base"
fi
if ! "$py" -c 'import akshare,yfinance,exchange_calendars' >/dev/null 2>&1; then
  "$py" -m pip install --no-compile -r requirements.lock
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
swift build -c release --disable-sandbox --cache-path .build/spm-cache
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
out="$stage/Fourier.app/Contents"
mkdir -p "$out/MacOS" "$out/Resources/docs" "$out/Resources/vendor"
cp .build/release/Fourier "$out/MacOS/Fourier"
mkdir -p "$out/Frameworks"
clang -O2 -fobjc-arc -mmacosx-version-min=14.0 -dynamiclib -framework AppKit \
  Sources/WindLogin/Window.m -o "$out/Frameworks/FourierWindLogin.dylib"
codesign --force --sign - "$out/Frameworks/FourierWindLogin.dylib"
cp scripts/Info.plist "$out/Info.plist"
icon_colors=$("$py" -c 'import tomllib; print(",".join(tomllib.load(open("tamon.toml","rb"))["ui"]["icon_colors"]))')
icon_style=$("$py" -c 'import tomllib; print(tomllib.load(open("tamon.toml","rb"))["ui"].get("icon_style","paper"))')
icon_spec=$("$py" -c 'import json,sys,tomllib; ui=tomllib.load(open("tamon.toml","rb"))["ui"]; print(json.dumps(ui.get("icon_styles",{}).get(sys.argv[1],{})))' "$icon_style")
swift scripts/icon.swift .build/Fourier.iconset "$icon_colors" "$icon_style" "$icon_spec"
"$py" scripts/icns.py .build/Fourier.iconset "$out/Resources/Fourier.icns"
# The executable embeds CPython. Our Mach-O extensions resolve Python symbols from it.
# Stage from scratch so older package payloads cannot survive an upgrade.
rsync -a --exclude __pycache__ --exclude '*.pyc' --exclude '*.a' \
  --exclude '/include/' --exclude '/share/' --exclude '/lib/libpython*.dylib' \
  --exclude '/lib/tcl*' --exclude '/lib/tk*' --exclude '/lib/itcl*' --exclude '/lib/thread*' \
  --exclude '/lib/libtcl*' --exclude 'idlelib' --exclude 'ensurepip' --exclude 'tkinter' \
  --exclude 'site-packages/pip' --exclude 'site-packages/pip-*.dist-info' \
  --exclude 'site-packages/py_mini_racer' --exclude 'site-packages/mini_racer-*.dist-info' \
  --exclude 'site-packages/*/tests' "$base/python/" "$out/Resources/python/"
site="$out/Resources/python/lib/python3.12/site-packages"
cp scripts/runtime/apple_javascript.py "$site/py_mini_racer.py"
while IFS= read -r -d '' binary; do
  if [[ "$(lipo -archs "$binary")" == *x86_64* ]]; then
    lipo "$binary" -thin arm64 -output "$binary.arm"
    mv "$binary.arm" "$binary"
    codesign --force --sign - "$binary"
  fi
done < <(find "$site" -type f \( -name '*.so' -o -name '*.dylib' \) -print0)
rsync -a --exclude __pycache__ engine/ "$out/Resources/engine/"
rsync -a --exclude __pycache__ --exclude Image --exclude App --exclude Debug --exclude Script vendor/chanpy/ "$out/Resources/vendor/chanpy/"
cp tamon.toml "$out/Resources/"
cp -R docs/methods "$out/Resources/docs/"
rsync -a docs/learn/ "$out/Resources/learn/"
codesign --force --sign - --timestamp=none "$stage/Fourier.app"
codesign --verify --deep --strict "$stage/Fourier.app"
"$out/Resources/python/bin/python3.12" -BI -c 'import akshare, yfinance, exchange_calendars, sqlite3; from py_mini_racer import MiniRacer; assert MiniRacer().eval("6*7") == 42'
ditto -c -k --keepParent --norsrc --noextattr "$stage/Fourier.app" "$stage/Fourier-macOS-arm64.zip"
if [[ -d dist/Fourier.app ]]; then mv dist/Fourier.app "$stage/previous.app"; fi
mv "$stage/Fourier.app" dist/Fourier.app
mv "$stage/Fourier-macOS-arm64.zip" dist/Fourier-macOS-arm64.zip
