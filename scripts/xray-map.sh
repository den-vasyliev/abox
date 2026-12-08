#!/usr/bin/env bash
# Builds alwayson/map/abox-services.yaml into the graph snapshot the alwayson
# chart gives x-ray (alwayson/chart/templates/map.yaml). The snapshot is made
# with the running x-ray's own embedder, so the two match. Needs the cluster
# and docker. Bump the chart version afterwards: make alwayson-publish.
set -euo pipefail
cd "$(dirname "$0")/.."

image=$(kubectl -n xray get deploy xray -o jsonpath='{.spec.template.spec.containers[0].image}')
tmp=$(mktemp -d)
cp alwayson/map/abox-services.yaml "$tmp/"
chmod 777 "$tmp" # the image runs as its own user

kubectl -n xray port-forward deploy/xray 18090:8090 >/dev/null 2>&1 &
pf=$!
trap 'kill $pf 2>/dev/null || true' EXIT
for _ in $(seq 1 30); do
  curl -s -o /dev/null http://127.0.0.1:18090 && break
  sleep 1
done

docker run --rm --network host -v "$tmp:/w" "$image" graph servicemap \
  --in /w/abox-services.yaml --label abox-services --snapshot-dir /w \
  --embedding-endpoint http://127.0.0.1:18090 --embedding-model nomic \
  --embedding-dims 256 --embedding-max-input-chars 8192
cp "$tmp/abox-services.graph.gob.gz" alwayson/chart/files/
echo "alwayson/chart/files/abox-services.graph.gob.gz written"
