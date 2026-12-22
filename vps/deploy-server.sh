#!/bin/sh
# Đẩy mã nguồn server lên VPS, build bằng Docker và khởi động lại.
set -e
D="$(cd "$(dirname "$0")" && pwd)"
tar -C "$D/../server" -czf - . | "$D/ssh.sh" '
set -e
mkdir -p /opt/k24meet/web /opt/k24meet/server.new; cd /opt/k24meet
tar -xzf - -C server.new
rm -rf server.old; [ -d server ] && mv server server.old; mv server.new server
cp server/deploy/docker-compose.yaml docker-compose.yaml
if [ ! -f .env ]; then
  umask 077
  { grep -E "^LIVEKIT_" /opt/livekit/.env
    echo "MYSQL_PASSWORD=$(openssl rand -hex 24)"; echo "MYSQL_ROOT_PASSWORD=$(openssl rand -hex 24)"; } > .env
fi
docker compose up -d --build --quiet-pull </dev/null 2>&1 | tail -15
i=0; until curl -sf --haproxy-protocol -m 3 http://127.0.0.1:8090/api/healthz; do
  i=$((i+1)); [ $i -ge 60 ] && { docker compose logs --tail 30 </dev/null; exit 1; }; sleep 1; done
echo " server OK"'
