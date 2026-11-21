#!/usr/bin/env bash
# Installerar ArgoCD, exponerar UI på NodePort 30080 (HTTP), sätter slumpat admin-lösenord,
# kopplar GitHub-repot och applicerar Application-manifesten i <repo>/argocd/.
#
# GitHub-åtkomst: ARGOCD_GITHUB_TOKEN (fine-grained PAT, Contents: Read-only) i miljöns
# inställningar blir ArgoCD-secret 'repo-github'. Poddtrafik fångas transparent av
# sessionens proxy, så ArgoCD behöver bara lita på proxyns CA.
source "$(dirname "$0")/lib.sh"
api_ok || die "k3s svarar inte, kör setup-k3s.sh först"
[[ -n "${ARGOCD_GITHUB_TOKEN:-}" ]] || die "ARGOCD_GITHUB_TOKEN saknas: lägg in en fine-grained PAT (Contents: Read-only) i miljöns inställningar och starta en ny session"

REPO_URL="${ARGOCD_REPO_URL:-$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null | sed -E 's#^git@github.com:#https://github.com/#; s#(\.git)?$#.git#')}"
[[ "$REPO_URL" == https://github.com/* ]] || die "kunde inte avgöra GitHub-repo (sätt ARGOCD_REPO_URL)"
REPO_URL=$(echo "$REPO_URL" | sed -E 's#https://[^@/]+@#https://#')   # ta bort ev. inbäddade uppgifter

# Allt som pods läser vid start skapas FÖRE installationen (install.yaml har tomma
# versioner av dessa objekt; med en EGEN field manager behåller server-side apply vår
# data, med samma manager tas den bort!). Då behövs
# inga omstarter av argocd-server eller repo-server efteråt.
log "ArgoCD: förkonfiguration (insecure-läge, proxy-CA, GitHub-åtkomst)"
kubectl get ns argocd >/dev/null 2>&1 || kubectl create namespace argocd
kubectl -n argocd create configmap argocd-cmd-params-cm --from-literal=server.insecure=true \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts --field-manager=k3s-argocd-preconfig -f - >/dev/null
[[ -f /root/.ccr/ca-bundle.crt ]] || die "sessionens CA-bundle saknas: /root/.ccr/ca-bundle.crt"
proxy_ca_pem > $STATE/proxy-ca.pem
N=$(grep -c 'BEGIN CERT' $STATE/proxy-ca.pem || true)
(( N >= 2 )) || warn "hittade bara $N Anthropic-CA i bundlen (väntade 2), git kan få x509-fel"
echo "$N proxy-CA-certifikat för github.com"
kubectl -n argocd create configmap argocd-tls-certs-cm --from-file=github.com=$STATE/proxy-ca.pem \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts --field-manager=k3s-argocd-preconfig -f - >/dev/null
echo "repo: $REPO_URL"
kubectl -n argocd create secret generic repo-github \
  --from-literal=type=git --from-literal=url="$REPO_URL" \
  --from-literal=username=x-access-token --from-literal=password="$ARGOCD_GITHUB_TOKEN" \
  --dry-run=client -o yaml | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
  | kubectl apply -f - >/dev/null

log "ArgoCD: installation"
# up.sh laddar ner manifestet i förväg medan k3s startar; använd det om det är färskt.
INSTALL=$STATE/argocd-install.yaml
if [[ ! -s $INSTALL ]] || [[ -n "$(find $INSTALL -mmin +60)" ]]; then
  curl -sSfL -o $INSTALL.tmp https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
  mv $INSTALL.tmp $INSTALL
fi
kubectl apply -n argocd --server-side --force-conflicts -f $INSTALL >/dev/null
kubectl -n argocd patch svc argocd-server -p '{"spec":{"type":"NodePort","ports":[{"name":"https","port":443,"targetPort":8080,"nodePort":30443},{"name":"http","port":80,"targetPort":8080,"nodePort":30080}]}}' >/dev/null
for d in argocd-server argocd-repo-server argocd-redis; do
  kubectl -n argocd rollout status deploy/$d --timeout=300s >/dev/null
done
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null
kubectl -n argocd get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'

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
# argocd-server läser om argocd-secret direkt, ingen omstart behövs.
login_code() { curl -s -o /dev/null -w '%{http_code}' -m 5 -H 'Content-Type: application/json' \
  -X POST http://127.0.0.1:30080/api/v1/session -d "{\"username\":\"admin\",\"password\":\"$ADMIN_PW\"}"; }
for _ in $(seq 30); do CODE=$(login_code); [[ "$CODE" == 200 ]] && break; sleep 1; done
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
  # Vänta tills alla appar är Synced + Healthy (max 2 min) i stället för en fast paus.
  for _ in $(seq 60); do
    kubectl -n argocd get applications -o jsonpath='{range .items[*]}{.status.sync.status}/{.status.health.status}{"\n"}{end}' \
      | grep -qv '^Synced/Healthy$' || break
    sleep 2
  done
  kubectl -n argocd get applications -o custom-columns='APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision,FEL:.status.conditions[*].message'
else
  echo "(inga Application-manifest i argocd/)"
fi
