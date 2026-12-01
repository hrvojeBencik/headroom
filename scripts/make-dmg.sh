#!/bin/bash
# Usage: scripts/make-dmg.sh <path to Headroom.app> <version>
# Writes build/Headroom-<version>.dmg containing the app and an Applications link.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <app path> <version>" >&2
  exit 2
fi

APP="$1"
VERSION="$2"

if [ ! -d "$APP" ] || [ "${APP%.app}" = "$APP" ]; then
  echo "error: '$APP' is not an .app bundle" >&2
  exit 1
fi
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$ ]]; then
  echo "error: '$VERSION' is not a version like 0.1.0" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/build/Headroom-$VERSION.dmg"
mkdir -p "$ROOT/build"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

ditto "$APP" "$STAGING/Headroom.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create -volname Headroom -srcfolder "$STAGING" -ov -format UDZO "$OUT"
echo "$OUT"
