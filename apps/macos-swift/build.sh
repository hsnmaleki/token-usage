#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="OxyUsage"
OUT="build/Token Usage.app"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

swiftc -O -swift-version 5 \
    Sources/Models.swift Sources/Store.swift Sources/Views.swift Sources/main.swift \
    -o "$OUT/Contents/MacOS/$APP_NAME" \
    -lsqlite3

cp Info.plist "$OUT/Contents/Info.plist"
codesign --force --sign - "$OUT" >/dev/null 2>&1 || true

echo "Built $OUT"
echo "Run with: open \"$OUT\""
