#!/bin/sh
# Commit và đẩy lên GitHub. Chạy bằng Git Bash:
#   ./push.sh "nội dung thay đổi"           chỉ đẩy mã nguồn
#   ./push.sh "nội dung thay đổi" v1.0.1    đẩy và gắn tag để Codemagic build Android, iOS, macOS
set -e
cd "$(dirname "$0")"
MSG="${1:?Thiếu nội dung thay đổi. Ví dụ: ./push.sh \"sửa giao diện\"}"
TAG="$2"
case "$TAG" in ''|v[0-9]*) ;; *) echo "Tag phải có dạng v1.0.1"; exit 1 ;; esac

git add -A
# Chặn đẩy nhầm file bí mật hoặc mật khẩu VPS lên GitHub.
BAD="$(git diff --cached --name-only --diff-filter=d | grep -E '(^|/)(vps\.config|\.env|key\.properties)$|\.(p8|p12|jks|keystore|mobileprovision)$' || true)"
PASS="$(sed -n 's/^pass=//p' vps/vps.config 2>/dev/null | tr -d '\r\n')"
[ -n "$PASS" ] && BAD="$BAD$(printf '%s\n' "$PASS" | git grep --cached -lF -f - || true)"
if [ -n "$BAD" ]; then
  echo "DỪNG: các file sau chứa bí mật, chưa đẩy gì lên:"; echo "$BAD"; git reset -q; exit 1
fi

git diff --cached --quiet || git commit -q -m "$MSG"
git push -u origin main
if [ -n "$TAG" ]; then git tag "$TAG"; git push origin "$TAG"; fi
echo "Xong: $(git log -1 --format='%h %s') $TAG"
