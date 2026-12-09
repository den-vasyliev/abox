#!/usr/bin/env bash
# Keep Docker's and containerd's data on /tmp, where a Codespace has its large
# disk (/ is 32G and fills up). Existing data is copied, the old copy is left in
# place until `scripts/docker-tmp.sh clean`.
#
# GitHub wipes /tmp when a Codespace stops: the cluster is then gone and
# `make run` builds it again.
set -euo pipefail

log() { echo "[$(date '+%H:%M:%S')] docker-tmp: $*"; }

DOCKER_DIR=/tmp/docker
CONTAINERD_DIR=/tmp/containerd
NODES="abox-control-plane abox-worker abox-worker2"

[ "$(uname -s)" = Linux ] || { log "not Linux, nothing to do"; exit 0; }
[ -n "${CODESPACES:-}${CODESPACE_NAME:-}" ] || { log "not a Codespace, nothing to do"; exit 0; }
sudo -n true 2>/dev/null || { log "no passwordless sudo, nothing to do"; exit 0; }

root=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)

if [ "${1:-}" = clean ]; then
  [ "$root" = "$DOCKER_DIR" ] || { log "Docker is not on /tmp, keeping everything"; exit 1; }
  sudo find /var/lib/docker /var/lib/containerd -mindepth 1 -delete 2>/dev/null || true
  log "removed the old copies; $(df -h / | awk 'NR==2{print $4}') free on /"
  exit 0
fi

# /tmp carries a default ACL without the execute bit; unpacked image layers would
# inherit it and non-root containers could not start (scripts/fix-docker-acl.sh).
if ! command -v setfacl >/dev/null 2>&1; then
  sudo apt-get update -qq >/dev/null && sudo apt-get install -y -qq acl >/dev/null
fi
sudo setfacl -k /tmp

if [ "$root" = "$DOCKER_DIR" ]; then
  log "Docker is on /tmp already"
  exit 0
fi

running=$(docker ps -q)
log "stopping containers and Docker"
[ -z "$running" ] || docker stop -t 30 $running >/dev/null
sudo pkill -x dockerd || true
sudo pkill -x containerd || true
for _ in $(seq 60); do pgrep -x 'dockerd|containerd' >/dev/null || break; sleep 1; done

log "copying data to /tmp (a few minutes)"
sudo mkdir -p "$DOCKER_DIR" "$CONTAINERD_DIR"
sudo rsync -aHAXS --numeric-ids /var/lib/docker/ "$DOCKER_DIR/"
sudo rsync -aHAXS --numeric-ids /var/lib/containerd/ "$CONTAINERD_DIR/"

log "pointing Docker and containerd at /tmp"
sudo mkdir -p /etc/docker
current=$(sudo cat /etc/docker/daemon.json 2>/dev/null || true)
printf '%s' "${current:-{\}}" | jq --arg d "$DOCKER_DIR" '."data-root" = $d' | sudo tee /etc/docker/daemon.json >/dev/null
sudo sed -i "s|^root = .*|root = '$CONTAINERD_DIR'|" /etc/containerd/config.toml

log "starting Docker"
sudo setsid /usr/local/share/docker-init.sh true </dev/null >/tmp/docker-init.log 2>&1
for _ in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 2; done
docker info --format 'data-root {{.DockerRootDir}}'

for c in $(docker ps -a --format '{{.Names}}' | grep -x -e kind-registry -e 'kindccm-.*' || true) $NODES; do
  docker start "$c" >/dev/null 2>&1 || log "could not start $c"
done
bash "$(dirname "${BASH_SOURCE[0]}")/fix-docker-acl.sh" || true
log "done; check the cluster, then run: scripts/docker-tmp.sh clean"
