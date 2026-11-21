#!/usr/bin/env bash
# Startar hela kedjan så parallellt som möjligt:
#   bakgrund: devtunnel-CLI + nedladdning av ArgoCD-manifestet (medan k3s startar)
#   förgrund: setup-k3s.sh -> setup-argocd.sh
#   sist:     devtunnel.sh host, om användaren redan är inloggad i Dev Tunnels
# Kör 'devtunnel.sh login' FÖRE detta skript och visa koden för användaren direkt,
# så loggar hen in medan klustret byggs.
source "$(dirname "$0")/lib.sh"
S="$SKILL_DIR/scripts"
T0=$SECONDS
t() { printf '[%3ds] %s\n' $((SECONDS - T0)) "$*"; }

bash "$S/devtunnel.sh" install > $STATE/devtunnel-install.log 2>&1 &
DT=$!
( curl -sSfL -o $STATE/argocd-install.yaml.tmp \
    https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml \
  && mv $STATE/argocd-install.yaml.tmp $STATE/argocd-install.yaml ) &

t "k3s";    bash "$S/setup-k3s.sh"
t "ArgoCD"; bash "$S/setup-argocd.sh"
wait $DT || warn "devtunnel-CLI kunde inte installeras, se $STATE/devtunnel-install.log"
if devtunnel user show 2>/dev/null | grep -q 'Logged in'; then
  t "devtunnel"; bash "$S/devtunnel.sh" host
else
  t "devtunnel: inte inloggad än. Kör '$S/devtunnel.sh host' när användaren loggat in."
fi
t "klart"
