---
name: k3s-argocd
description: Sätter upp (eller startar om) en k3s-nod med ArgoCD i Claude Code-molnmiljön, kopplar ArgoCD till detta GitHub-repo och exponerar ArgoCD-UI:t i webbläsaren via Microsoft Dev Tunnels. Använd när användaren vill sätta upp, starta, starta om eller felsöka k3s, ArgoCD, GitOps-synk från repot eller Dev Tunnel-länken.
---

# k3s + ArgoCD + Microsoft Dev Tunnels

Allt är skriptat i `scripts/`. Skripten är idempotenta: kör om dem när något har dött.
State, lösenord och loggar hamnar i `/root/k3s-argocd/` och **aldrig i repot**.

## Arbetsflöde

Kör från repots rot. Ge kommandona generös timeout (5–10 min).

1. **Status först:** `bash .claude/skills/k3s-argocd/scripts/status.sh`. Den visar vad som redan kör, vad som ligger nere och vilket skript som startar det.
2. **k3s:** `bash .claude/skills/k3s-argocd/scripts/setup-k3s.sh` (cirka 1–2 min).
3. **ArgoCD:** `bash .claude/skills/k3s-argocd/scripts/setup-argocd.sh` (cirka 2 min).
   - Installerar ArgoCD (stable) och sätter UI:t på NodePort 30080 (HTTP).
   - Sätter ett slumpat admin-lösenord.
   - Konfigurerar GitHub-åtkomst, se nedan.
   - Applicerar alla `argocd/*.yaml` med `__REPO_URL__` ersatt av repots URL.
4. **Dev Tunnels-inloggning:** `bash .claude/skills/k3s-argocd/scripts/devtunnel.sh login`
   - Skriptet skriver ut en URL (`https://login.microsoft.com/device`) och en kod. **Visa båda för användaren** och be hen logga in med sitt Microsoft-konto. Vänta sedan på klartecken.
   - Kontrollera med `devtunnel.sh status`.
   - Använd inte GitHub-inloggning (`-g`): sessionens proxy blockerar `github.com/login/device/code` med 403.
5. **Tunnel:** `bash .claude/skills/k3s-argocd/scripts/devtunnel.sh host`
   - Återanvänder användarens privata tunnel med etiketten `k3s-argocd`, eller skapar en. URL:en är densamma mellan sessioner.
   - Varje port i `DEVTUNNEL_PORTS` (standard `30080 30081`) får en egen URL, `https://<id>-<port>.<region>.devtunnels.ms`. 30080 är ArgoCD och 30081 är exempelappen `hello`.
   - Ett anonymt anrop ska ge 302 (kräver Microsoft-inloggning).
6. **Till användaren:**
   - Ge tunnel-URL:erna, som också finns i `/root/k3s-argocd/devtunnel-urls`. Användaren loggar först in med Microsoft i webbläsaren och sedan i ArgoCD som `admin`.
   - **Admin-lösenordet:** kopiera `/root/k3s-argocd/argocd-admin-password` till sessionens scratchpad-katalog och ge den fullständiga sökvägen. Användaren kan inte öppna `/root` i appen. Skriv inte lösenordet i chatten om hen inte ber om det.

## GitHub-åtkomst för ArgoCD

`setup-argocd.sh` väljer läge automatiskt:

- **`ARGOCD_GITHUB_TOKEN` satt** (rekommenderat): en fine-grained PAT med *Contents: Read-only* för bara detta repo, lagd som miljövariabel i miljöinställningarna.
  - Den blir en ArgoCD repo-secret (`repo-github`).
  - Poddtrafik fångas transparent av sessionens proxy och når GitHub med poddens egen token. ArgoCD behöver bara lita på proxyns CA (`argocd-tls-certs-cm`, nyckel `github.com`).
- **Token saknas** (relay-läge): `relay.py` vidarebefordrar `10.42.0.1:3128` till sessionens agent-proxy, och repo-servern får `HTTPS_PROXY` dit.
  - Proxyn lägger då in sessionens egen GitHub-åtkomst.
  - Det fungerar bara för repon som är **kopplade till sessionen**, och bara så länge sessionen lever.
  - Proxyporten (`HTTPS_PROXY`) kan ändras under sessionen. Då pekar relay fel: kör `start-relay.sh`, eller `status.sh` som visar det.

Lägg aldrig in token i repot eller i chatten. Be inte användaren klistra in den.

## Miljöspecifika fallgropar (redan hanterade i skripten)

| Problem | Symptom | Lösning i skripten |
|---|---|---|
| cgroup v1 | kubelet startar inte | `--kubelet-arg=fail-cgroupv1=false` |
| `oom_score_adj` nekas trots CAP_SYS_RESOURCE | pod-sandboxar faller: `failed to update /proc/self/oom_score_adj: Permission denied` | `restrict_oom_score_adj = true` i `config.toml.tmpl` och omstart |
| `pkill -x k3s` träffar inte servern | den nya k3s-processen dör direkt utan att det märks | `pgrep -f '^k3s server'` och `kill <pid>` |
| apiserver når kubelet via proxyn | `kubectl logs/exec` ger EOF mot `:10250` | nodens IP läggs i `NO_PROXY` när k3s startas |
| ingen systemd, bakgrundsprocesser dör mellan svar | sidan eller tunneln slutar svara | `status.sh`, sedan rätt skript igen |
| bara TLS på port 443 ut | Cloudflare Quick Tunnel (port 7844, SRV-uppslag), SSH-tunnlar och localtunnel fungerar inte | Dev Tunnels (HTTPS och WebSocket på 443) |

## Lägga till fler appar

Lägg Kubernetes-manifest under `apps/<namn>/` och en Application i `argocd/<namn>.yaml`. Använd `argocd/hello.yaml` som mall, med `repoURL: __REPO_URL__`. Pusha till `main` och kör `setup-argocd.sh` igen, eller `kubectl apply` av den nya Application-filen med URL:en ersatt.

För att nå appen i webbläsaren: ge dess Service en egen NodePort, till exempel 30082, och kör `DEVTUNNEL_PORTS="30080 30081 30082" bash .claude/skills/k3s-argocd/scripts/devtunnel.sh host`. Lägg gärna till porten i standardlistan i `devtunnel.sh`.
