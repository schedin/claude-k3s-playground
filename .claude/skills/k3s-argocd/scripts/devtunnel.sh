#!/usr/bin/env bash
# Microsoft Dev Tunnels framför ArgoCD (NodePort 30080) och apparna (t.ex. hello på 30081).
# Varje port får en egen URL: https://<id>-<port>.<region>.devtunnels.ms
# Portlista: DEVTUNNEL_PORTS (standard "30080 30081 30082"). Första porten är ArgoCD.
#   devtunnel.sh install - installerar bara CLI:t (används av up.sh i bakgrunden).
#   devtunnel.sh login   - startar inloggning med enhetskod (Microsoft-konto) i bakgrunden,
#                          skriver ut URL + kod som användaren ska ange. GitHub-inloggning
#                          blockeras av sessionens proxy, använd inte -g.
#   devtunnel.sh host    - återanvänder (eller skapar) en privat tunnel med etiketten
#                          k3s-argocd och startar hosting. URL:en är stabil mellan sessioner
#                          så länge tunneln används minst var 30:e dag.
#   devtunnel.sh status  - visar inloggning, tunnel och om hosting kör.
source "$(dirname "$0")/lib.sh"
LABEL=k3s-argocd
read -r -a PORTS <<< "${DEVTUNNEL_PORTS:-30080 30081 30082}"
PORT=${PORTS[0]}

install_cli() {
  command -v devtunnel >/dev/null && return
  log "devtunnel: installerar CLI"
  local D; D=$(mktemp -d)
  curl -sSfL -o "$D/devtunnel" https://aka.ms/TunnelsCliDownload/linux-x64 || die "kunde inte ladda ner devtunnel"
  install -m 0755 "$D/devtunnel" /usr/local/bin/devtunnel && rm -rf "$D"
}
logged_in() { devtunnel user show 2>/dev/null | grep -q '^Logged in as'; }
tunnel_id() { devtunnel list --labels "$LABEL" -j 2>/dev/null | python3 -I -c 'import json,sys; t=json.load(sys.stdin).get("tunnels",[]); print(t[0]["tunnelId"] if t else "")' 2>/dev/null || true; }

case "${1:-}" in
  install)
    install_cli
    ;;
  login)
    install_cli
    if logged_in; then devtunnel user show; exit 0; fi
    pkill -f 'devtunnel user login' || true
    setsid nohup devtunnel user login -d > $STATE/devtunnel-login.log 2>&1 < /dev/null &
    for _ in $(seq 20); do grep -q 'enter the code' $STATE/devtunnel-login.log && break; sleep 1; done
    cat $STATE/devtunnel-login.log
    echo "(Väntar i bakgrunden. Kontrollera med: $0 status)"
    ;;
  host)
    install_cli
    logged_in || die "inte inloggad i devtunnel, kör: $0 login"
    curl -sf -m 5 http://127.0.0.1:$PORT/api/version >/dev/null || warn "ArgoCD svarar inte på port $PORT just nu"
    ID=$(tunnel_id)
    if [[ -z "$ID" ]]; then
      log "devtunnel: skapar privat tunnel (etikett $LABEL)"
      devtunnel create --labels "$LABEL" --description "ArgoCD i k3s (Claude Code)" -e 30d >/dev/null
      ID=$(tunnel_id); [[ -n "$ID" ]] || die "kunde inte skapa tunnel"
    fi
    for p in "${PORTS[@]}"; do
      devtunnel port show "$ID" -p "$p" >/dev/null 2>&1 || devtunnel port create "$ID" -p "$p" --protocol http >/dev/null
    done
    pkill -f 'devtunnel host' || true; sleep 1
    setsid nohup devtunnel host "$ID" > $STATE/devtunnel-host.log 2>&1 < /dev/null &
    for _ in $(seq 30); do grep -q 'Ready to accept connections' $STATE/devtunnel-host.log && break; sleep 1; done
    cat $STATE/devtunnel-host.log
    grep -q 'Ready to accept connections' $STATE/devtunnel-host.log || die "tunneln kom inte upp"
    : > $STATE/devtunnel-urls
    for p in "${PORTS[@]}"; do
      U=$(grep -oE "https://[a-z0-9-]+-$p\.[a-z0-9.]+devtunnels\.ms" $STATE/devtunnel-host.log | grep -v inspect | head -1)
      [[ -n "$U" ]] || { warn "ingen URL för port $p i loggen"; continue; }
      echo "$p $U" >> $STATE/devtunnel-urls
      CODE=$(curl -s -o /dev/null -w '%{http_code}' -m 20 "$U/" || true)
      echo "port $p: $U   (anonymt: HTTP $CODE; 302 = kräver Microsoft-inloggning, som väntat)"
    done
    head -1 $STATE/devtunnel-urls | awk '{print $2}' > $STATE/devtunnel-url
    ;;
  status)
    install_cli
    devtunnel user show 2>&1 | head -1
    echo "tunnel: $(tunnel_id)"
    cat $STATE/devtunnel-urls 2>/dev/null | sed 's/^/  port /' || true
    pgrep -f 'devtunnel host' >/dev/null && echo "hosting: kör" || echo "hosting: kör INTE (starta: $0 host)"
    ;;
  *) echo "användning: $0 install|login|host|status"; exit 2 ;;
esac
