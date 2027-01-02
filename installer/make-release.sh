#!/bin/bash
# make-release.sh <FMXPaint.exe (Win64 Release)> <out dir> [ISCC command]
#
# Builds the Inno Setup installer from installer/FMXPaint.iss and packs the
# two release zips:
#   FMXPaint-<version>-win64-setup.zip     the setup exe
#   FMXPaint-<version>-win64-portable.zip  FMXPaint.exe and LICENSE.txt
# plus SHA256SUMS.txt for both.
#
# ISCC defaults to Inno Setup run under Wine from C:\InnoSetup7; on Windows
# (Git Bash) pass e.g. "/c/Program Files (x86)/Inno Setup 7/ISCC.exe".
set -euo pipefail
EXE=$(realpath "$1"); OUT=$(realpath -m "$2"); ISCC=${3:-wine C:\\InnoSetup7\\ISCC.exe}
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(dirname "$HERE")
mkdir -p "$OUT"
# the product version from the exe's version resource (UTF-16 "ProductVersion")
VER=$(python3 -I - "$EXE" <<'E'
import sys, re
d = open(sys.argv[1], 'rb').read()
k = 'ProductVersion'.encode('utf-16-le')
i = d.find(k)
if i < 0: sys.exit('no ProductVersion in ' + sys.argv[1])
j = i + len(k)
while d[j:j+2] == b'\0\0': j += 2
s = d[j:j+64].decode('utf-16-le', 'ignore').split('\0')[0]
print(s.strip())
E
)
[ -n "$VER" ] || { echo "no version"; exit 1; }
echo "FMXPaint $VER"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
# ISCC reads ..\LICENSE relative to the script: build from a copy of the tree
cp -r "$HERE" "$WORK/installer"; cp "$ROOT/LICENSE" "$ROOT/README.md" "$WORK/"
cp "$EXE" "$WORK/FMXPaint.exe"
( cd "$WORK/installer"
  case "$ISCC" in
    wine*) SRC="Z:$(echo "$WORK/FMXPaint.exe" | tr / '\\')" ;;
    *) SRC="$WORK/FMXPaint.exe" ;;
  esac
  $ISCC /Q "/DSourceExe=$SRC" FMXPaint.iss )
SETUP="$WORK/installer/Output/FMXPaint-$VER-win64-setup.exe"
[ -f "$SETUP" ] || { echo "ISCC made no $SETUP"; exit 1; }
rm -f "$OUT/FMXPaint-$VER-win64-setup.zip" "$OUT/FMXPaint-$VER-win64-portable.zip"
( cd "$WORK/installer/Output" && zip -q -9 -X "$OUT/FMXPaint-$VER-win64-setup.zip" "$(basename "$SETUP")" )
mkdir "$WORK/portable"; cp "$EXE" "$WORK/portable/FMXPaint.exe"; cp "$ROOT/LICENSE" "$WORK/portable/LICENSE.txt"
( cd "$WORK/portable" && zip -q -9 -X "$OUT/FMXPaint-$VER-win64-portable.zip" FMXPaint.exe LICENSE.txt )
( cd "$OUT" && sha256sum "FMXPaint-$VER-win64-setup.zip" "FMXPaint-$VER-win64-portable.zip" > SHA256SUMS.txt )
ls -l "$OUT"
