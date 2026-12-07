#!/usr/bin/env bash
# Give the alwayson pod and the alwayson AX Task their own x-ray tenant, agent
# and key (make alwayson-xray). Needs an x-ray admin token in XRAY_ADMIN_TOKEN:
# x-ray prints it once, at its first start (releases/xray.yaml). Running it
# again replaces both keys.
set -euo pipefail
: "${XRAY_ADMIN_TOKEN:?export XRAY_ADMIN_TOKEN first}"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
python3 "$(dirname "$0")/alwayson-xray.py"
kubectl -n alwayson rollout restart deploy/alwayson
kubectl -n alwayson rollout status deploy/alwayson --timeout=3m
