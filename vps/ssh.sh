#!/bin/sh
# Mở SSH tới VPS theo vps.config. Vd: ./ssh.sh 'docker ps'
D="$(cd "$(dirname "$0")" && pwd)"
get() { sed -n "s/^$1=//p" "$D/vps.config" | tr -d '\r\n'; }
export SSH_ASKPASS="$D/askpass.sh" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
exec ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=20 -o PubkeyAuthentication=no \
  -o NumberOfPasswordPrompts=1 -p "$(get port)" "$(get user)@$(get ip)" "$@"
