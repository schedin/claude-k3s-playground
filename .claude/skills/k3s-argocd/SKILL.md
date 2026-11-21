---
name: k3s-argocd
description: Sätter upp (eller startar om) en k3s-nod med ArgoCD i Claude Code-molnmiljön, kopplar ArgoCD till detta GitHub-repo och exponerar ArgoCD-UI:t i webbläsaren via Microsoft Dev Tunnels. Använd när användaren vill sätta upp, starta, starta om eller felsöka k3s, ArgoCD, GitOps-synk från repot eller Dev Tunnel-länken.
---

# k3s + ArgoCD + Microsoft Dev Tunnels

Allt är skriptat i `scripts/`. Skripten är idempotenta: kör om dem när något har dött.
State, lösenord och loggar hamnar i `/root/k3s-argocd/` och **aldrig i repot**.

## Arbetsflöde (mål: snabb start, ca 1,5 min)

Kör från repots rot.

1. **Status:** `bash .claude/skills/k3s-argocd/scripts/status.sh`. Den visar vad som redan kör. Om allt är OK, hoppa till steg 4.
2. **Dev Tunnels-inloggning FÖRST:** `bash .claude/skills/k3s-argocd/scripts/devtunnel.sh login`.
   - Det tar några sekunder. Om användaren redan är inloggad skrivs bara kontot ut.
   - Annars skriver skriptet ut en URL (`https://login.microsoft.com/device`) och en kod. **Skriv båda till användaren direkt i en textrad, innan nästa verktygsanrop**, så kan hen logga in medan klustret byggs. Vänta inte på klartecken.
   - Använd inte GitHub-inloggning (`-g`): proxyn blockerar den.
3. **Allt annat:** `bash .claude/skills/k3s-argocd/scripts/up.sh`. Ge kommandot timeout 600000 och kör det i förgrunden.
   - Kör k3s → ArgoCD → tunnel och skriver ut tider.
   - Installerar devtunnel-CLI och laddar ner ArgoCD-manifestet parallellt med k3s.
   - Startar tunneln om användaren hunnit logga in, annars kör du `devtunnel.sh host` när hen säger till.
   - Delskripten (`setup-k3s.sh`, `setup-argocd.sh`, `devtunnel.sh host`) är idempotenta och kan köras var för sig när något har dött.
4. **Till användaren:**
   - Ge URL:erna ur `/root/k3s-argocd/devtunnel-urls`. Port 30080 är ArgoCD, 30081 är exempelappen `hello`. Användaren loggar först in med Microsoft och sedan i ArgoCD som `admin`.
   - Kopiera `/root/k3s-argocd/argocd-admin-password` till sessionens scratchpad och ge den fullständiga sökvägen. Användaren kan inte öppna `/root`. Skriv inte lösenordet i chatten.

State, lösenord och loggar hamnar i `/root/k3s-argocd/` och **aldrig i repot**.

## GitHub-åtkomst: alltid token

`ARGOCD_GITHUB_TOKEN` måste finnas som miljövariabel i miljöinställningarna: en fine-grained PAT med *Contents: Read-only* för bara detta repo. Annars stoppar `setup-argocd.sh` med ett felmeddelande.

- Token blir ArgoCD-secret `repo-github`.
- Poddtrafik fångas transparent av sessionens proxy, så ArgoCD behöver bara lita på proxyns CA (`argocd-tls-certs-cm`, nyckel `github.com`).
- Det finns inget relay-läge.
- Lägg aldrig in token i repot eller i chatten, och be inte användaren klistra in den.

## Varför det går fort (behåll detta vid ändringar)

- **Förkonfiguration före installation:** `argocd-cmd-params-cm` (`server.insecure`), `argocd-tls-certs-cm` och `repo-github` skapas innan `install.yaml` appliceras. Då behöver argocd-server och repo-server inga omstarter.
  - Förkonfigurationen måste appliceras med **egen field manager** (`--field-manager=k3s-argocd-preconfig`).
  - Med samma manager som installationen tar server-side apply bort vår `data`, eftersom install.yaml har tomma versioner av objekten. Symptomet är att admin-inloggningen ger HTTP 307 (servern är inte i insecure-läge).
- **Admin-lösenordet** patchas in i `argocd-secret` medan servern kör. Den läser in det direkt, så ingen omstart behövs.
- **Inga fasta `sleep`:** allt pollar. Vänta på att coredns-deploymenten finns innan `rollout status`, för noden kan bli Ready före den.
- **Parallellt:** CLI-installation och manifest-nedladdning sker under k3s-start, och användarens inloggning sker under hela bygget.
- **Kvarvarande kostnad:** k3s måste startas två gånger, eftersom containerd-mallen bara kan patchas efter första genereringen (cirka 15 s). Image-pullar för ArgoCD tar cirka 10 s, parallellt.

## Miljöspecifika fallgropar (redan hanterade i skripten)

| Problem | Symptom | Lösning i skripten |
|---|---|---|
| cgroup v1 | kubelet startar inte | `--kubelet-arg=fail-cgroupv1=false` |
| `oom_score_adj` nekas trots CAP_SYS_RESOURCE | pod-sandboxar faller: `failed to update /proc/self/oom_score_adj: Permission denied` | `restrict_oom_score_adj = true` i `config.toml.tmpl` och omstart |
| `pkill -x k3s` träffar inte servern | den nya k3s-processen dör direkt utan att det märks | `pgrep -f '^k3s server'` och `kill <pid>` |
| apiserver når kubelet via proxyn | `kubectl logs/exec` ger EOF mot `:10250` | nodens IP läggs i `NO_PROXY` när k3s startas |
| ingen systemd, bakgrundsprocesser dör mellan svar | sidan eller tunneln slutar svara | `status.sh`, sedan rätt skript (eller `up.sh`) igen |
| bara TLS på port 443 ut | Cloudflare Quick Tunnel (port 7844, SRV-uppslag), SSH-tunnlar och localtunnel fungerar inte | Dev Tunnels (HTTPS och WebSocket på 443) |

## Lägga till fler appar

Lägg Kubernetes-manifest under `apps/<namn>/` och en Application i `argocd/<namn>.yaml`. Använd `argocd/hello.yaml` som mall, med `repoURL: __REPO_URL__`. Pusha till `main` och kör `setup-argocd.sh` igen, eller `kubectl apply` av den nya Application-filen med URL:en ersatt.

För att nå appen i webbläsaren: ge dess Service en egen NodePort, till exempel 30082, och kör `DEVTUNNEL_PORTS="30080 30081 30082" bash .claude/skills/k3s-argocd/scripts/devtunnel.sh host`. Lägg gärna till porten i standardlistan i `devtunnel.sh`.
