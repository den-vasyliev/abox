#!/usr/bin/env bash
# Run alwayson as an Agent Substrate actor (make alwayson-actor, after
# make alwayson-image). Needs docker, kubectl, kubectl ate, the Secrets from
# make seed, and releases/substrate.yaml as published (atelet rewrites
# localhost:* image refs to kind-registry:5000; atespace alwayson may read
# Secrets of namespace alwayson).
set -euo pipefail
cd "$(dirname "$0")"
REGISTRY=${REGISTRY:-localhost:5001}   # atelet rewrites localhost:* to kind-registry:5000
ATESPACE=alwayson
ACTOR=alwayson

# atelet pulls actor images itself (kind load does not reach it), by digest,
# and over plain HTTP only from localhost: a registry on the kind network.
if ! docker inspect kind-registry >/dev/null 2>&1; then
  docker run -d --restart=always --name kind-registry --network kind -p 127.0.0.1:5001:5000 registry:2 >/dev/null
fi
ref="$REGISTRY/alwayson-incluster:dev"
docker tag alwayson-incluster:dev "$ref"
docker push -q "$ref" >/dev/null
digest=$(docker image inspect --format '{{join .RepoDigests "\n"}}' "$ref" | grep "^$REGISTRY/" | head -1 | cut -d@ -f2)
export IMAGE="$REGISTRY/alwayson-incluster@$digest"

kubectl apply -f rbac.yaml
kubectl apply -f workerpool.yaml
kubectl -n alwayson wait workerpool/alwayson-actors --for=jsonpath='{.status.readyReplicas}'=1 --timeout=5m
for _ in $(seq 30); do
  KUBE_TOKEN=$(kubectl -n alwayson get secret alwayson-actor-token -o jsonpath='{.data.token}' | base64 -d) && [ -n "$KUBE_TOKEN" ] && break
  sleep 1
done
KUBE_CA_DATA=$(kubectl -n alwayson get secret alwayson-actor-token -o jsonpath='{.data.ca\.crt}')
export KUBE_TOKEN KUBE_CA_DATA

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
envsubst '${IMAGE} ${KUBE_TOKEN} ${KUBE_CA_DATA}' <actor-template.yaml.tmpl >"$tmp/actor-template.yaml"

kubectl ate get atespace "$ATESPACE" >/dev/null 2>&1 || kubectl ate create atespace "$ATESPACE"
# Templates are immutable: replace the actor and its template on every deploy.
kubectl ate delete actor "$ACTOR" -a "$ATESPACE" >/dev/null 2>&1 || true
kubectl ate delete actor-template "$ACTOR" -a "$ATESPACE" >/dev/null 2>&1 || true
kubectl ate create actor-template -f "$tmp/actor-template.yaml"
kubectl ate create actor "$ACTOR" -a "$ATESPACE" --template "$ATESPACE/$ACTOR"
kubectl ate create egress-policy "$ACTOR" -a "$ATESPACE" -f egress-policy.yaml
kubectl ate resume actor "$ACTOR" -a "$ATESPACE"
kubectl ate get actor "$ACTOR" -a "$ATESPACE"
echo "image: $IMAGE"
