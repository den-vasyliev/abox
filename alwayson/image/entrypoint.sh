#!/bin/sh
# Runs alwayson with the args it is given.
# In a Deployment the Pod's ServiceAccount is used (in-cluster config).
# In an Agent Substrate actor there is no ServiceAccount mount: the template
# passes KUBE_TOKEN and KUBE_CA_DATA, and this writes a kubeconfig for the API
# server, reached through the actor's tls_passthrough egress rule. KUBECONFIG
# is exported so kubernetes-mcp-server (a child of alwayson) uses it too.
set -eu
if [ -n "${KUBE_TOKEN:-}" ]; then
  : "${KUBE_CA_DATA:?KUBE_CA_DATA is required with KUBE_TOKEN}"
  server="${KUBE_SERVER:-https://kubernetes.default.svc.cluster.local}"
  cfg="${TMPDIR:-/tmp}/kubeconfig"
  umask 077
  cat >"$cfg" <<KCFG
apiVersion: v1
kind: Config
clusters:
- name: cluster
  cluster:
    server: $server
    certificate-authority-data: $KUBE_CA_DATA
users:
- name: alwayson
  user:
    token: $KUBE_TOKEN
contexts:
- name: alwayson
  context: {cluster: cluster, user: alwayson}
current-context: alwayson
KCFG
  unset KUBE_TOKEN KUBE_CA_DATA
  export KUBECONFIG="$cfg"
  exec /usr/local/bin/alwayson --kubeconfig "$cfg" "$@"
fi
exec /usr/local/bin/alwayson "$@"
