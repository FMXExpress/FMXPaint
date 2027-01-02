#!/bin/bash
# publish-release.sh <dir with the release files> [commit]
#
# Checks the files make-release.sh wrote (both zips, SHA256SUMS.txt, and
# RELEASE-NOTES.md if present, else the CHANGELOG section) and publishes
# GitHub release v<version> with gh, tagging <commit> (default: HEAD).
# Needs gh signed in with write access to the repository.
set -euo pipefail
DIR=$(realpath "$1"); ROOT=$(cd "$(dirname "$0")/.." && pwd)
COMMIT=$(git -C "$ROOT" rev-parse "${2:-HEAD}")
SETUP=$(ls "$DIR"/FMXPaint-*-win64-setup.zip | head -1)
VER=$(basename "$SETUP" | sed -E 's/^FMXPaint-(.*)-win64-setup\.zip$/\1/')
PORT="$DIR/FMXPaint-$VER-win64-portable.zip"
[ -f "$PORT" ] || { echo "missing $PORT"; exit 1; }
( cd "$DIR" && sha256sum -c SHA256SUMS.txt )
# the version in the repo at that commit must match the files
git -C "$ROOT" show "$COMMIT:app/FMXPaintVer.rc" | grep -q "\"ProductVersion\", \"$VER\\\\0\"" \
  || { echo "app/FMXPaintVer.rc at $COMMIT is not version $VER"; exit 1; }
NOTES="$DIR/RELEASE-NOTES.md"
if [ ! -f "$NOTES" ]; then
  NOTES=$(mktemp)
  awk -v v="## $VER" '$0 ~ "^"v {p=1; next} /^## / {p=0} p' "$ROOT/CHANGELOG.md" > "$NOTES"
fi
echo "Publishing FMXPaint $VER at $COMMIT"
gh release create "v$VER" --repo FMXExpress/FMXPaint --target "$COMMIT" \
  --title "FMXPaint $VER" --notes-file "$NOTES" \
  "$SETUP" "$PORT" "$DIR/SHA256SUMS.txt"
