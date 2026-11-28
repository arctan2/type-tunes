#!/bin/bash
# One-line install + run (point TT_ZIP_URL at wherever you host the zip):
#   curl -fsSL https://raw.githubusercontent.com/arctan2/type-tunes/main/install.sh | bash
set -euo pipefail

ZIP_URL="${TT_ZIP_URL:-https://github.com/arctan2/type-tunes/releases/latest/download/TypeTunes.zip}"
DEST="$HOME/Applications"
TMP="$(mktemp -d)"

mkdir -p "$DEST"
curl -fsSL "$ZIP_URL" -o "$TMP/tt.zip"
pkill -x TypeTunes 2>/dev/null || true
rm -rf "$DEST/TypeTunes.app"
ditto -x -k "$TMP/tt.zip" "$DEST"
xattr -cr "$DEST/TypeTunes.app" 2>/dev/null || true
rm -rf "$TMP"
open "$DEST/TypeTunes.app"
