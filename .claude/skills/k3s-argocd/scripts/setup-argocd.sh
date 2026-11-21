#!/usr/bin/env bash
# Installerar ArgoCD, exponerar UI på NodePort 30080 (HTTP), sätter slumpat admin-lösenord,
# kopplar GitHub-repot och applicerar Application-manifesten i <repo>/argocd/.
#
# GitHub-åtkomst, två lägen:
#   ARGOCD_GITHUB_TOKEN satt  -> ArgoCD får en egen repo-secret (fine-grained PAT, read-only).
#                                Ingen relay behövs; poddtrafik når GitHub direkt via sessionens
#                                transparenta proxy, ArgoCD behöver bara lita på proxyns CA.
#   ARGOCD_GITHUB_TOKEN saknas -> relay-läge: repo-server går via relay.py till sessionens
#                                agent-proxy, som lägger in sessionens GitHub-åtkomst
#                                (bara repon som är kopplade till sessionen).
source "$(dirname "$0")/lib.sh"
api_ok || die "k3s svarar inte, kör setup-k3s.sh först"

REPO_URL="${ARGOCD_REPO_URL:-$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null | sed -E 's#^git@github.com:#https://github.com/#; s#(\.git)?$#.git#')}"
[[ "$REPO_URL" == https://github.com/* ]] || die "kunde inte avgöra GitHub-repo (sätt ARGOCD_REPO_URL)"
REPO_URL=$(echo "$REPO_URL" | sed -E 's#https://[^@/]+@#https://#')   # ta bort ev. inbäddade uppgifter

log "ArgoCD: installation"
kubectl get ns argocd >/dev/null 2>&1 || kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml >/dev/null
sleep 5
kubectl -n argocd wait --for=condition=Ready pods --all --timeout=300s >/dev/null
kubectl -n argocd get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'

log "ArgoCD: NodePort 30080 (HTTP) och insecure-läge"
kubectl -n argocd patch svc argocd-server -p '{"spec":{"type":"NodePort","ports":[{"name":"https","port":443,"targetPort":8080,"nodePort":30443},{"name":"http","port":80,"targetPort":8080,"nodePort":30080}]}}' >/dev/null
kubectl -n argocd patch cm argocd-cmd-params-cm --type merge -p '{"data":{"server.insecure":"true"}}' >/dev/null

log "ArgoCD: lita på sessionens proxy-CA:er för github.com"
[[ -f /root/.ccr/ca-bundle.crt ]] || die "sessionens CA-bundle saknas: /root/.ccr/ca-bundle.crt"
proxy_ca_pem > $STATE/proxy-ca.pem
N=$(grep -c 'BEGIN CERT' $STATE/proxy-ca.pem || true)
(( N >= 2 )) || warn "hittade bara $N Anthropic-CA i bundlen (väntade 2), git kan få x509-fel"
echo "$N CA-certifikat"
kubectl -n argocd create configmap argocd-tls-certs-cm --from-file=github.com=$STATE/proxy-ca.pem \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f - >/dev/null

log "ArgoCD: GitHub-åtkomst för $REPO_URL"
if [[ -n "${ARGOCD_GITHUB_TOKEN:-}" ]]; then
  echo "läge: egen token (ARGOCD_GITHUB_TOKEN)"
  kubectl -n argocd create secret generic repo-github \
    --from-literal=type=git --from-literal=url="$REPO_URL" \
    --from-literal=username=x-access-token --from-literal=password="$ARGOCD_GITHUB_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n argocd label secret repo-github argocd.argoproj.io/secret-type=repository --overwrite >/dev/null
  kubectl -n argocd set env deploy/argocd-repo-server HTTPS_PROXY- NO_PROXY- >/dev/null
  pkill -f 'relay.py' || true
else
  echo "läge: relay via sessionens GitHub-åtkomst (ARGOCD_GITHUB_TOKEN saknas)"
  kubectl -n argocd delete secret repo-github --ignore-not-found >/dev/null
  bash "$SKILL_DIR/scripts/start-relay.sh"
  kubectl -n argocd set env deploy/argocd-repo-server \
    HTTPS_PROXY=http://10.42.0.1:3128 \
    NO_PROXY=localhost,127.0.0.1,argocd-redis,argocd-repo-server,kubernetes.default.svc,.svc,.cluster.local,10.42.0.0/16,10.43.0.0/16 >/dev/null
fi
kubectl -n argocd rollout restart deploy/argocd-repo-server >/dev/null
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=180s >/dev/null

log "ArgoCD: admin-lösenord"
if [[ ! -s $STATE/argocd-admin-password ]]; then
  head -c 24 /dev/urandom | base64 | tr -d '/+=' | head -c 24 > $STATE/argocd-admin-password
  chmod 600 $STATE/argocd-admin-password
fi
ADMIN_PW=$(cat $STATE/argocd-admin-password)
HASH=$(kubectl -n argocd exec deploy/argocd-server -- argocd account bcrypt --password "$ADMIN_PW")
kubectl -n argocd patch secret argocd-secret \
  -p "{\"stringData\":{\"admin.password\":\"$HASH\",\"admin.passwordMtime\":\"$(date -u +%FT%TZ)\"}}" >/dev/null
kubectl -n argocd delete secret argocd-initial-admin-secret --ignore-not-found >/dev/null
kubectl -n argocd rollout restart deploy argocd-server >/dev/null
kubectl -n argocd rollout status deploy argocd-server --timeout=180s >/dev/null
for _ in $(seq 30); do curl -sf http://127.0.0.1:30080/api/version >/dev/null && break; sleep 2; done
CODE=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
  -X POST http://127.0.0.1:30080/api/v1/session -d "{\"username\":\"admin\",\"password\":\"$ADMIN_PW\"}")
[[ "$CODE" == 200 ]] || die "admin-inloggning gav HTTP $CODE"
echo "admin-inloggning OK (lösenord i $STATE/argocd-admin-password)"

log "ArgoCD: applikationer från $REPO_ROOT/argocd/"
shopt -s nullglob
APPS=("$REPO_ROOT"/argocd/*.yaml)
if (( ${#APPS[@]} )); then
  for f in "${APPS[@]}"; do sed "s#__REPO_URL__#$REPO_URL#g" "$f" | kubectl apply -n argocd -f -; done
  # Tvinga omedelbar uppdatering (annars väntar ArgoCD upp till 3 min)
  for a in $(kubectl -n argocd get applications -o name); do
    kubectl -n argocd annotate "$a" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
  done
  sleep 30
  kubectl -n argocd get applications -o custom-columns='APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision,FEL:.status.conditions[*].message'
else
  echo "(inga Application-manifest i argocd/)"
fi
