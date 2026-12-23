#!/bin/sh
# Build bản Windows x64. Chạy bằng Git Bash: ./build-windows.sh
# Kết quả: dist/K24Meet-windows.zip
set -e
cd "$(dirname "$0")"
mkdir -p dist
OUT="$PWD/dist/K24Meet-windows.zip"
export PUB_CACHE="${PUB_CACHE:-E:\\tools\\pub-cache}"
cd client
"${FLUTTER_HOME:-/e/tools/flutter}/bin/flutter.bat" build windows --release
rm -f "$OUT"
cd build/windows/x64/runner/Release
# Kèm thư viện Visual C++ để chạy được trên máy chưa cài sẵn.
CRT="$(ls -d "/c/Program Files/Microsoft Visual Studio/2022/"*/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT | tail -1)"
cp "$CRT"/msvcp140*.dll "$CRT"/vcruntime140*.dll .
/c/Windows/System32/tar.exe -a -cf "$(cygpath -w "$OUT")" *
ls -lh "$OUT"
