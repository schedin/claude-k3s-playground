#!/usr/bin/env bash
# Startar (om) relay.py: 10.42.0.1:3128 -> sessionens agent-proxy på 127.0.0.1:<port>.
# Startas om om proxyporten har ändrats.
source "$(dirname "$0")/lib.sh"
PORT=$(proxy_port) || true
[[ -n "${PORT:-}" ]] || die "HTTPS_PROXY saknas, ingen agent-proxy att relä till"
if pgrep -f 'relay.py' >/dev/null && grep -q -- "-> $PORT\$" $STATE/relay.log 2>/dev/null; then
  echo "relay kör redan (-> $PORT)"; exit 0
fi
pkill -f 'relay.py' || true
for _ in $(seq 30); do ip -4 addr show cni0 2>/dev/null | grep -q 10.42.0.1 && break; sleep 2; done
setsid nohup python3 -I "$SKILL_DIR/scripts/relay.py" > $STATE/relay.log 2>&1 < /dev/null &
sleep 2
grep -q "relay ->" $STATE/relay.log || { cat $STATE/relay.log; die "relay startade inte"; }
cat $STATE/relay.log
