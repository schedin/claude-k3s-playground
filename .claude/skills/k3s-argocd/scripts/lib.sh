# Gemensamma variabler och hjälpfunktioner. Sourcas av övriga skript.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
STATE=/root/k3s-argocd            # lösenord, loggar, state (aldrig i repot)
mkdir -p "$STATE" /var/log/k3s
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'VARNING: %s\n' "$*" >&2; }
die()  { printf '\nSTOPP: %s\n' "$*" >&2; exit 1; }

k3s_pid() { pgrep -f '^k3s server' | head -1 || true; }
api_ok()  { kubectl get --raw /readyz >/dev/null 2>&1; }

# Sessionens agent-proxy. Porten kan ändras under sessionen, läs alltid färskt.
proxy_port() { [[ -n "${HTTPS_PROXY:-}" ]] && echo "${HTTPS_PROXY##*:}"; }

# Skriver ut alla Anthropic-CA:er ur sessionens CA-bundle. Det behövs två:
#  - "CCR agent-proxy interception CA": trafik via HTTPS_PROXY (relay-läge)
#  - "sandbox-egress-gateway ... Egress Gateway CA": poddars transparenta väg ut (token-läge)
proxy_ca_pem() {
  python3 -I - <<'EOF'
import re, subprocess
pems = re.findall(r'-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----',
                  open('/root/.ccr/ca-bundle.crt').read(), re.S)
out = [p for p in pems if 'Anthropic' in subprocess.run(
    ['openssl', 'x509', '-noout', '-subject'], input=p, capture_output=True, text=True).stdout]
print('\n'.join(out))
EOF
}
