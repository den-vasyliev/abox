#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG=/tmp/setup.log
exec > >(tee -a "$LOG") 2>&1

log() { echo "[$(date '+%H:%M:%S')] $*"; }

log "=== k8sdiy-env setup start ==="

# Detect the platform once. kind and cloud-provider-kind both publish
# linux/darwin builds for amd64/arm64 under the same naming scheme.
case "$(uname -s)" in
  Linux)  PLATFORM_OS=linux ;;
  Darwin) PLATFORM_OS=darwin ;;
  *)      PLATFORM_OS= ;;
esac
case "$(uname -m)" in
  x86_64|amd64)  PLATFORM_ARCH=amd64 ;;
  arm64|aarch64) PLATFORM_ARCH=arm64 ;;
  *)             PLATFORM_ARCH= ;;
esac
if [[ -z "${PLATFORM_OS}" || -z "${PLATFORM_ARCH}" ]]; then
  log "Unsupported platform $(uname -s)/$(uname -m); binary installs will be skipped"
fi

# Install OpenTofu
# Skipped when present: the installer asks the GitHub API for the latest
# release, which fails when the API throttles, and a re-run of `make run`
# would stop here for nothing.
if command -v tofu >/dev/null 2>&1; then
  log "OpenTofu already installed ($(tofu version | head -1))"
else
  log "Installing OpenTofu..."
  curl -fsSL https://get.opentofu.org/install-opentofu.sh | sh -s -- --install-method standalone
  log "OpenTofu installed"
fi

# Install kind CLI. The cluster itself is created by the tehcyx/kind Terraform
# provider, which embeds kind, but the CLI is needed for node-level work:
# kind get nodes, kind load docker-image, kind export logs.
if command -v kind >/dev/null 2>&1; then
  log "kind already installed ($(kind version))"
elif [[ -n "${PLATFORM_OS}" && -n "${PLATFORM_ARCH}" ]]; then
  log "Installing kind..."
  KIND_VERSION=v0.33.0
  curl -fsSLo /tmp/kind "https://kind.sigs.k8s.io/dl/${KIND_VERSION}/kind-${PLATFORM_OS}-${PLATFORM_ARCH}"
  sudo install -m 0755 /tmp/kind /usr/local/bin/kind
  rm -f /tmp/kind
  log "kind installed ($(kind version))"
else
  log "Skipping kind install"
fi

# Install K9s
log "Installing K9s..."
curl -sS https://webi.sh/k9s | sh
log "K9s installed"

# Add aliases to bashrc
cat >> ~/.bashrc <<'EOF'

# k8sdiy-env aliases
alias kk="EDITOR='code --wait' k9s"
alias tf=tofu
alias k=kubectl
EOF

# In a Codespace, / is small and /tmp is large: keep Docker's data there, and
# clear the ACL on /tmp that would stop non-root images from starting.
log "Moving Docker to /tmp..."
bash "${SCRIPT_DIR}/docker-tmp.sh"
bash "${SCRIPT_DIR}/fix-docker-acl.sh"

# Repair nested-Docker egress before anything tries to pull an image. See
# scripts/fix-egress.sh for why Codespaces needs this.
log "Checking Docker egress..."
bash "${SCRIPT_DIR}/fix-egress.sh"

# Initialize Tofu
log "Running tofu init..."
cd bootstrap
tofu init
log "tofu init done"

# A Codespace restart wipes Docker's data-root -- it lives under /tmp -- and
# takes the kind cluster with it, while the OpenTofu state still describes one.
# so the first refresh dials an API server that is gone and the plan dies before
# it can rebuild anything:
#
#   Error: Get "https://127.0.0.1:33713/api/v1/namespaces/flux-operator-bootstrap":
#   dial tcp 127.0.0.1:33713: connect: connection refused
#
# If state names a cluster kind no longer has, the state is describing something
# that does not exist. Drop it and let the apply build from nothing; there is
# nothing to orphan.
# command -v kind first: without it "kind get clusters" fails and every cluster
# looks absent, which would prune the state of a perfectly healthy one.
# The state is read into a variable: under pipefail, "tofu state list | grep -q"
# fails when grep leaves early.
STATE="$(tofu state list 2>/dev/null || true)"
if command -v kind >/dev/null 2>&1 \
   && grep -qx 'kind_cluster.this' <<<"${STATE}" \
   && ! kind get clusters 2>/dev/null | grep -qxF "${CLUSTER_NAME:-abox}"; then
  log "state describes cluster '${CLUSTER_NAME:-abox}', kind has no such cluster -- pruning stale state"
  for addr in $(tofu state list 2>/dev/null); do
    tofu state rm "${addr}" >/dev/null 2>&1 || log "could not remove ${addr} from state"
  done
  log "stale state pruned"
fi

log "Running tofu apply..."
tofu apply -auto-approve
log "tofu apply done"

# The bootstrap Job and every Flux-managed image are pulled by kubelet on the
# kind nodes, so confirm the nodes can actually reach a registry.
bash "${SCRIPT_DIR}/fix-egress.sh" verify abox \
  || log "WARNING: nodes cannot reach a registry, Flux will not reconcile"

export KUBECONFIG=~/.kube/config

cd ..

# Secrets the kagent 1.0 / Agent Substrate releases need and Git must not hold
# (CA pools, database passwords, the model key). Flux reconciles the releases
# on its own; their pods wait for these and then start. Set OPENAI_API_KEY
# first for agents that can answer.
log "Creating kagent and Substrate secrets..."
bash "${SCRIPT_DIR}/seed.sh"

# Install cloud-provider-kind (LoadBalancer support)
if [[ -n "${PLATFORM_OS}" && -n "${PLATFORM_ARCH}" ]]; then
  log "Installing cloud-provider-kind..."
  CPK_VERSION=0.11.1
  CPK_URL="https://github.com/kubernetes-sigs/cloud-provider-kind/releases/download/v${CPK_VERSION}/cloud-provider-kind_${CPK_VERSION}_${PLATFORM_OS}_${PLATFORM_ARCH}.tar.gz"
  curl -fsSL "$CPK_URL" -o /tmp/cloud-provider-kind.tar.gz
  tar -xzf /tmp/cloud-provider-kind.tar.gz -C /tmp cloud-provider-kind
  rm -f /tmp/cloud-provider-kind.tar.gz
  nohup /tmp/cloud-provider-kind > /tmp/cloud-provider-kind.log 2>&1 &
  log "cloud-provider-kind started (pid $!)"
else
  log "Skipping cloud-provider-kind install"
fi

# AX CLI and AX Studio on this machine, on this cluster.
bash "${SCRIPT_DIR}/ax.sh" || log "WARNING: AX Studio did not start; run 'make studio'"

# alwayson's memory keys. x-ray prints its admin token once, at its first start;
# it is read from the log here and not printed.
log "Waiting for x-ray and alwayson, then making alwayson's memory keys..."
if kubectl -n xray wait --for=create deploy/xray --timeout=15m \
   && kubectl -n xray rollout status deploy/xray --timeout=10m \
   && kubectl -n alwayson wait --for=create deploy/alwayson --timeout=20m; then
  # The agent starts on a settled cluster: the warnings of the bootstrap itself
  # would otherwise become its first issues.
  kubectl wait helmrelease --all -A --for=condition=Ready --timeout=20m || log "WARNING: not every release is ready"
  kubectl delete events -A --all >/dev/null 2>&1 || true
  XRAY_ADMIN_TOKEN="$(kubectl -n xray logs deploy/xray -c xray | grep -A4 'no working admin' | grep -oE 'xat_[A-Za-z0-9_-]+' | head -1 || true)"
  if [[ -n "${XRAY_ADMIN_TOKEN}" ]]; then
    XRAY_ADMIN_TOKEN="${XRAY_ADMIN_TOKEN}" bash "${SCRIPT_DIR}/alwayson-xray.sh" \
      || log "WARNING: memory keys not made; run XRAY_ADMIN_TOKEN=... make alwayson-xray"
  else
    log "x-ray did not print an admin token: its keys exist already"
  fi
  unset XRAY_ADMIN_TOKEN
else
  log "WARNING: x-ray or alwayson did not come up; run XRAY_ADMIN_TOKEN=... make alwayson-xray later"
fi

python3 "${SCRIPT_DIR}/matrix-clean.py" || log "WARNING: chat not tidied; run python3 scripts/matrix-clean.py"

log "=== setup complete ==="
