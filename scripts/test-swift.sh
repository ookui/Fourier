#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Command Line Tools ship Swift Testing without XCTest. Some CLT releases do not
# propagate the macro plug-in search path into the test target's module build.
compiler=$(xcrun --find swiftc)
options=(test)
if [[ "$compiler" == */CommandLineTools/usr/bin/swiftc ]]; then
  options+=(--disable-xctest --enable-swift-testing)
  plugins="${compiler%/usr/bin/swiftc}/usr/lib/swift/host/plugins/testing"
  if [[ -f "$plugins/libTestingMacros.dylib" ]]; then
    options+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
  fi
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"
exec xcrun swift "${options[@]}" "$@"
