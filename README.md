# claude-k3s-playground

GitOps-lekplats för ArgoCD på k3s.

- `apps/hello/` – liten exempelapp (traefik/whoami) som ArgoCD synkar till namespace `hello`.
  Exponeras på NodePort 30081.

Ändra till exempel `replicas` i `apps/hello/deployment.yaml`, pusha, så synkar ArgoCD ändringen.
