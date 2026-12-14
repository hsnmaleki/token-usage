#!/usr/bin/env sh
# One-line installer for macOS: downloads the latest Token Usage .dmg and installs the app.
set -eu

REPO="hsnmaleki/token-usage"
APP_NAME="Token Usage"

echo "==> Finding latest release of $REPO ..."
LATEST_URL="https://api.github.com/repos/$REPO/releases/latest"
ASSET_URL="$(curl -fsSL "$LATEST_URL" | grep -o '"browser_download_url": "[^"]*\.dmg"' | head -n1 | cut -d'"' -f4 || true)"
if [ -z "${ASSET_URL:-}" ]; then
  # fallback: pick aarch64 dmg if arch-specific assets exist
  ASSET_URL="$(curl -fsSL "$LATEST_URL" | grep -o '"browser_download_url": "[^"]*"' | grep -i 'macos\|darwin\|aarch64' | head -n1 | cut -d'"' -f4 || true)"
fi
if [ -z "${ASSET_URL:-}" ]; then
  echo "Could not find a .dmg asset. Download manually: https://github.com/$REPO/releases" >&2
  exit 1
fi

TMP="$(mktemp -d)"
echo "==> Downloading $ASSET_URL"
curl -fL "$ASSET_URL" -o "$TMP/app.dmg"

echo "==> Mounting DMG ..."
MOUNT="$(hdiutil attach "$TMP/app.dmg" -nobrowse -readonly | grep -o '/Volumes/.*' | tail -n1)"
APP_PATH="$(find "$MOUNT" -maxdepth 2 -name '*.app' | head -n1)"
if [ -z "$APP_PATH" ]; then
  echo "No .app found inside DMG." >&2
  hdiutil detach "$MOUNT" || true
  exit 1
fi

DEST="/Applications/$(basename "$APP_PATH")"
echo "==> Installing to $DEST"
rm -rf "$DEST"
cp -R "$APP_PATH" "$DEST"
hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
rm -rf "$TMP"

# Unsigned build: remove quarantine so Gatekeeper does not block first launch.
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "Done. Launch '$APP_NAME' from /Applications."
