# claude-k3s-playground

GitOps-lekplats för ArgoCD på k3s.

- `apps/hello/` – liten exempelapp (traefik/whoami) som ArgoCD synkar till namespace `hello`.
  Exponeras på NodePort 30081.

Ändra till exempel `replicas` i `apps/hello/deployment.yaml`, pusha, så synkar ArgoCD ändringen.
- `apps/todo/` – Python-TODO-app som Helm-chart (listan sparas i webbläsaren). Koden ligger i `apps/todo/files/` och monteras via
  ConfigMap i en `python:3.15-alpine`-pod (start: `files/start.sh`). Ändra koden, pusha, så rullas
  podden om vid ArgoCD-synk. NodePort 30082.
