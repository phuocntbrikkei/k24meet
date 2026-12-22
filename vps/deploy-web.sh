#!/bin/sh
# Build Flutter web rồi đẩy lên VPS (mỗi lần một release, đổi symlink nên không gián đoạn).
# Flutter lấy từ FLUTTER_HOME, mặc định E:/tools/flutter
set -e
D="$(cd "$(dirname "$0")" && pwd)"
F="${FLUTTER_HOME:-/e/tools/flutter}"
export PUB_CACHE="${PUB_CACHE:-E:\\tools\\pub-cache}"
cd "$D/../client"
"$F/bin/flutter.bat" build web --release --no-web-resources-cdn
cd build/web
find . -type f \( -name '*.js' -o -name '*.wasm' -o -name '*.html' -o -name '*.json' -o -name '*.ttf' -o -name '*.otf' -o -name '*.symbols' \) -exec gzip -9kf {} +
R="$(date +%Y%m%d-%H%M%S)"
tar -czf - . | "$D/ssh.sh" "set -e; cd /opt/k24meet/web; mkdir -p releases/$R; tar -xzf - -C releases/$R
chmod -R a+rX releases/$R; ln -sfn releases/$R current.new; mv -T current.new current
ls -1d releases/* | head -n -3 | xargs -r rm -rf; echo web $R OK"
