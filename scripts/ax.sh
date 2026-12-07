#!/usr/bin/env bash
# Install the AX CLI and AX Studio on this machine and start Studio on the abox
# cluster (http://127.0.0.1:8080). The server side is releases/ax.yaml. Safe to
# run again: it restarts Studio.
set -euo pipefail

AX_VERSION="${AX_VERSION:-v0.4.0-rc.2}"   # keep in step with releases/ax.yaml
CLUSTER="${CLUSTER:-abox}"
PORT="${AX_STUDIO_PORT:-8080}"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
dir="$HOME/.ax/bin"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
log() { echo "[$(date '+%H:%M:%S')] ax: $*"; }

os="$(uname -s | tr '[:upper:]' '[:lower:]')"
arch="$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"

# Download one release binary and check it against the release's checksums.
fetch() { # REPO BINARY
  local base="https://github.com/$1/releases/download/${AX_VERSION}" asset="$2_${os}_${arch}.tar.gz" want got
  curl -fsSL -o "$tmp/$asset" "$base/$asset"
  curl -fsSL -o "$tmp/$2.sums" "$base/checksums.txt"
  want="$(awk -v f="$asset" '$2 == f {print $1}' "$tmp/$2.sums")"
  got="$(openssl dgst -sha256 "$tmp/$asset" | awk '{print $NF}')"
  [ -n "$want" ] && [ "$want" = "$got" ] || { echo "ax: $asset checksum mismatch" >&2; exit 1; }
  tar -xzf "$tmp/$asset" -C "$tmp" "$2"
  install -m 0755 "$tmp/$2" "$dir/$2"
  log "installed $2 ${AX_VERSION}"
}
mkdir -p "$dir"
fetch google/ax ax
fetch agentexecutor/studio ax-studio

# Studio asks `ax local` about a cluster of its own (ax-local). Answer with
# this one, and refuse to create or remove another.
cat > "$dir/ax-abox" <<EOF
#!/bin/sh
case " \$* " in
  *" --help "*) ;;
  *" local status "*) exec "$dir/ax" "\$@" --name "$CLUSTER" ;;
  *" local start "*|*" local stop "*|*" local delete "*)
    echo "AX here is part of the $CLUSTER cluster: use make run / make down" >&2; exit 1 ;;
esac
exec "$dir/ax" "\$@"
EOF
chmod +x "$dir/ax-abox"
grep -qs '.ax/bin' "$HOME/.bashrc" || echo 'export PATH="$HOME/.ax/bin:$PATH"' >> "$HOME/.bashrc"

# Studio offers to set up a cluster until the server answers, so wait for it.
log "waiting for ax-server (Flux installs it)"
for _ in $(seq 1 90); do
  kubectl --context "kind-$CLUSTER" -n ax-system get deploy ax-server >/dev/null 2>&1 && break
  sleep 10
done
kubectl --context "kind-$CLUSTER" -n ax-system rollout status deploy/ax-server --timeout=10m \
  || { echo "ax: ax-server is not ready; run 'make studio' again later" >&2; exit 1; }

pkill -x ax-studio 2>/dev/null && sleep 1 || true
nohup "$dir/ax-studio" --no-open --port "$PORT" --ax-bin "$dir/ax-abox" > /tmp/ax-studio.log 2>&1 &
sleep 2
curl -fsS "http://127.0.0.1:$PORT/healthz" >/dev/null || { cat /tmp/ax-studio.log >&2; exit 1; }
if [ -n "${CODESPACE_NAME:-}" ]; then
  log "AX Studio: https://${CODESPACE_NAME}-${PORT}.${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
else
  log "AX Studio: http://127.0.0.1:${PORT}"
fi
