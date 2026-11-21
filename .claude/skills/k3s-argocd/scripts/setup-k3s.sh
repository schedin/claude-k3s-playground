#!/usr/bin/env bash
# Installerar och startar k3s (en nod) i Claude Code-molnmiljön.
# Idempotent: kör igen om k3s har dött mellan svar.
source "$(dirname "$0")/lib.sh"

K3S_ARGS=(server --write-kubeconfig-mode 644 --disable traefik --disable metrics-server)
# cgroup v1 -> kubelet vägrar starta utan denna flagga
if [[ "$(stat -fc %T /sys/fs/cgroup)" != "cgroup2fs" ]]; then
  K3S_ARGS+=(--kubelet-arg=fail-cgroupv1=false)
fi

start_k3s() {
  # Nodens egen IP måste i NO_PROXY, annars går apiserver->kubelet via proxyn
  # och 'kubectl logs/exec' faller med EOF.
  local node_ip; node_ip=$(hostname -I | awk '{print $1}')
  NO_PROXY="${NO_PROXY:-},${node_ip}" no_proxy="${no_proxy:-},${node_ip}" \
    setsid nohup k3s "${K3S_ARGS[@]}" > /var/log/k3s/server.log 2>&1 < /dev/null &
}
stop_k3s() {
  local pid; pid=$(k3s_pid)
  [[ -n "$pid" ]] || return 0
  kill "$pid"            # OBS: 'pkill -x k3s' träffar INTE servern
  for _ in $(seq 30); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  pkill -f containerd-shim || true
  sleep 2
}

log "k3s: binär"
V=$(curl -sS -o /dev/null -w '%{redirect_url}' https://update.k3s.io/v1-release/channels/stable | sed 's#.*/##')
[[ -n "$V" ]] || die "kunde inte läsa k3s stable-version"
if ! k3s --version 2>/dev/null | grep -q "$V"; then
  if [[ -n "$(k3s_pid)" ]]; then stop_k3s; fi
  D=$(mktemp -d); VE=${V/+/%2B}
  curl -sSfL -o "$D/k3s"      "https://github.com/k3s-io/k3s/releases/download/$VE/k3s"
  curl -sSfL -o "$D/sums.txt" "https://github.com/k3s-io/k3s/releases/download/$VE/sha256sum-amd64.txt"
  (cd "$D" && grep ' k3s$' sums.txt | sha256sum -c -) || die "k3s checksumma stämmer inte"
  install -m 0755 "$D/k3s" /usr/local/bin/k3s
  rm -rf "$D"
fi
ln -sf /usr/local/bin/k3s /usr/local/bin/kubectl
k3s --version | head -1

log "k3s: start"
CTD=/var/lib/rancher/k3s/agent/etc/containerd
[[ -n "$(k3s_pid)" ]] || start_k3s
for _ in $(seq 60); do [[ -f $CTD/config.toml ]] && break; sleep 2; done
[[ -f $CTD/config.toml ]] || die "containerd-config skapades aldrig, se /var/log/k3s/server.log"

# runc får inte skriva /proc/self/oom_score_adj i sandlådan -> alla pod-sandboxar faller.
if ! grep -q restrict_oom_score_adj $CTD/config.toml; then
  log "k3s: lägger till restrict_oom_score_adj och startar om"
  cp $CTD/config.toml $CTD/config.toml.tmpl
  sed -i "/^\[plugins.'io.containerd.cri.v1.runtime'\]/a restrict_oom_score_adj = true" $CTD/config.toml.tmpl
  grep -q restrict_oom_score_adj $CTD/config.toml.tmpl || die "kunde inte patcha containerd-mallen (sektionsnamnet ändrat?)"
  stop_k3s
  start_k3s
fi

for _ in $(seq 120); do kubectl get nodes 2>/dev/null | grep -q ' Ready' && break; sleep 1; done
kubectl get nodes 2>/dev/null | grep -q ' Ready' || die "noden blev aldrig Ready, se /var/log/k3s/server.log"
for _ in $(seq 120); do kubectl -n kube-system get deploy coredns >/dev/null 2>&1 && break; sleep 1; done
kubectl -n kube-system rollout status deploy/coredns --timeout=180s
kubectl get nodes
