#!/usr/bin/env bash
# No vector of three or more 64 bit numbers in the app, nor in its tests.
#
# Swift 6.2.4 with -O spoils the memory of an `async` function that holds one
# ("freed pointer was not the last allocation", then a crash anywhere later);
# the debug build is fine. Found on 26/12/2026: a small program with
# SIMD3<Double> crashed every time, the same one with SIMD3<Float> never.
# Only what is written is seen: `SIMD3(1.0, 2, 3)` alone is a Double as well.
set -euo pipefail
cd "$(dirname "$0")/.."

if grep -rnE 'SIMD(3|4|8|16)<(Double|U?Int|U?Int64)>|simd_double[348]' App Packages CutmanMobileTests CutmanMobileUITests \
    --include='*.swift' --exclude-dir=.build | grep -vE ':[[:space:]]*//'; then
    echo "check-vectors: use SIMD3<Float>, or numbers one by one"
    exit 1
fi
echo "check-vectors: none"
