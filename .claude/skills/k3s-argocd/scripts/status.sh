#!/usr/bin/env bash
# Hälsokontroll av hela kedjan. Skriver vad som ligger nere och hur det startas igen.
source "$(dirname "$0")/lib.sh"
set +e
S="$SKILL_DIR/scripts"
ok()  { printf '  OK    %s\n' "$*"; }
bad() { printf '  NERE  %s\n' "$*"; }

echo "k3s-argocd status"
if [[ -n "$(k3s_pid)" ]] && api_ok; then ok "k3s (pid $(k3s_pid))"; else bad "k3s -> $S/setup-k3s.sh"; fi
if curl -sf -m 5 http://127.0.0.1:30080/api/version >/dev/null; then ok "ArgoCD $(curl -s -m 5 http://127.0.0.1:30080/api/version)"; else bad "ArgoCD på :30080 -> $S/setup-argocd.sh"; fi
if kubectl -n argocd get secret repo-github >/dev/null 2>&1; then ok "GitHub: egen token (repo-github)"
elif pgrep -f relay.py >/dev/null; then
  if grep -q -- "-> $(proxy_port)\$" $STATE/relay.log 2>/dev/null; then ok "GitHub: relay -> $(proxy_port)"
  else bad "relay pekar på gammal proxyport -> $S/start-relay.sh"; fi
else bad "GitHub-åtkomst (ingen token, ingen relay) -> $S/setup-argocd.sh"; fi
if pgrep -f 'devtunnel host' >/dev/null; then ok "devtunnel: $(tr "\n" " " < $STATE/devtunnel-urls 2>/dev/null)"; else bad "devtunnel -> $S/devtunnel.sh host"; fi
kubectl -n argocd get applications -o custom-columns='  APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status' 2>/dev/null
