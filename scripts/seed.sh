#!/usr/bin/env bash
# Create the Secrets the kagent 1.0 / Agent Substrate releases need and Git must
# not hold: the CA and JWT pools Substrate signs identities with, the database
# passwords, the ego token, the model API key, and alwayson's keys.
#
# Safe to run again: pools and passwords that exist are left alone (a pool or a
# password that changed would no longer match the identities and the database
# volume made from it); the connection-string Secrets are rebuilt from the
# passwords; the model key is replaced when $OPENAI_API_KEY is set.
#
# Values travel through 0600 files in a private temporary directory, never on a
# command line.
#
# Environment:
#   KUBECONFIG      the cluster (default ~/.kube/config)
#   OPENAI_API_KEY  the model key; without it a placeholder is created so the
#                   default agents start, and they cannot answer until it is set
#   ATE_VERSION     kubectl-ate release (default v1.0.1)
#   GEMINI_API_KEY, MCP_XRAY_TOKEN, GITHUB_PERSONAL_ACCESS_TOKEN
#   RUNWAY_API_TOKEN      optional: alwayson's video call
#                   alwayson's Gemini key, x-ray agent token (tenant alwayson)
#                   and GitHub token; each unset one gets a placeholder
set -euo pipefail
umask 077

ATE_VERSION="${ATE_VERSION:-v1.0.1}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
log() { echo "[$(date '+%H:%M:%S')] seed: $*"; }

# A Codespaces secret is in the environment of a terminal, not of every shell.
secrets_env=/workspaces/.codespaces/shared/.env-secrets
if [ -z "${GEMINI_API_KEY:-}" ] && [ -r "$secrets_env" ]; then
  value="$(sed -n 's/^GEMINI_API_KEY=//p' "$secrets_env")"
  [ -n "$value" ] && GEMINI_API_KEY="$(printf '%s' "$value" | base64 -d)" && export GEMINI_API_KEY
  unset value
fi
if [ -z "${RUNWAY_API_TOKEN:-}" ] && [ -r "$secrets_env" ]; then
  value="$(sed -n 's/^RUNWAY_API_TOKEN=//p' "$secrets_env")"
  [ -n "$value" ] && RUNWAY_API_TOKEN="$(printf '%s' "$value" | base64 -d)" && export RUNWAY_API_TOKEN
  unset value
fi
# The Codespaces secret is RUNWAY_API_TOKEN; alwayson reads the SDK's name.
RUNWAYML_API_SECRET="${RUNWAYML_API_SECRET:-${RUNWAY_API_TOKEN:-}}"

for bin in kubectl jq openssl curl; do
  command -v "$bin" >/dev/null || { echo "seed: $bin is required" >&2; exit 1; }
done

# kubectl-ate: the plugin that makes the pools.
if ! command -v kubectl-ate >/dev/null; then
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
  asset="kubectl-ate-${os}-${arch}"
  base="https://github.com/kagent-dev/substrate/releases/download/${ATE_VERSION}"
  log "installing kubectl-ate ${ATE_VERSION}"
  curl -fsSL -o "$tmp/$asset" "$base/$asset"
  curl -fsSL -o "$tmp/$asset.sha256" "$base/$asset.sha256"
  want="$(awk '{print $1}' "$tmp/$asset.sha256")"
  got="$(openssl dgst -sha256 "$tmp/$asset" | awk '{print $NF}')"
  [ "$want" = "$got" ] || { echo "seed: kubectl-ate checksum mismatch" >&2; exit 1; }
  chmod +x "$tmp/$asset"
  mkdir -p "$HOME/.local/bin"
  mv "$tmp/$asset" "$HOME/.local/bin/kubectl-ate"
  export PATH="$HOME/.local/bin:$PATH"
fi

have() { kubectl -n "$1" get secret "$2" >/dev/null 2>&1; }

ns() { kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null; }
ns podcertificate-controller-system
ns ate-system
ns kagent
ns ego
ns alwayson
ns ax-system
ns temporal
ns matrix

# CA pools that sign service DNS, database login and pod identity certificates.
for pool in service-dns-ca-pool postgres-ca-pool pod-identity-ca-pool; do
  if have podcertificate-controller-system "$pool"; then
    log "$pool exists"
  else
    kubectl ate admin make-ca-pool --ca-id=1 --key-type=ED25519 \
      --name="$pool" --secret-namespace=podcertificate-controller-system
    log "made $pool"
  fi
done

# Actor identity pools.
if have ate-system actor-id-jwt-pool; then
  log "actor-id-jwt-pool exists"
else
  kubectl ate admin make-jwt-pool --key-id=1 --name=actor-id-jwt-pool --secret-namespace=ate-system
  log "made actor-id-jwt-pool"
fi
if have ate-system actor-id-ca-pool; then
  log "actor-id-ca-pool exists"
else
  kubectl ate admin make-ca-pool --ca-id=1 --key-type=ED25519 \
    --name=actor-id-ca-pool --secret-namespace=ate-system
  log "made actor-id-ca-pool"
fi

# The egress CA: Substrate terminates outbound TLS at its egress gateway to
# inject model and MCP credentials. Without it every outbound HTTPS call from
# an agent fails.
if have ate-system egress-mitm-ca-pool; then
  log "egress-mitm-ca-pool exists"
else
  kubectl ate admin make-ca-pool --ca-id=1 --key-type=ECDSAP256 \
    --name=egress-mitm-ca-pool --secret-namespace=ate-system
  log "made egress-mitm-ca-pool"
fi

# The actor identity root certificate the Substrate API server reads.
if ! have ate-system actor-id-ca-certs; then
  kubectl -n ate-system get secret actor-id-ca-pool -o jsonpath='{.data.pool}' \
    | base64 --decode \
    | jq -r '.CAs[0].RootCertificateDER' | base64 --decode \
    | openssl x509 -inform der -outform pem > "$tmp/ca.crt"
  kubectl -n ate-system create secret generic actor-id-ca-certs \
    --from-file=ca.crt="$tmp/ca.crt"
  log "made actor-id-ca-certs"
fi

# Database passwords: made once. The database volume is initialised with them
# on its first start, so they must not change afterwards.
if have kagent postgres-credentials; then
  log "postgres-credentials exists"
else
  for k in ADMIN KAGENT_OWNER KAGENT_READWRITE SUBSTRATE_OWNER SUBSTRATE_READWRITE; do
    openssl rand -hex 24 | tr -d '\n' > "$tmp/${k}_PASSWORD"
  done
  kubectl -n kagent create secret generic postgres-credentials \
    --from-file=ADMIN_PASSWORD="$tmp/ADMIN_PASSWORD" \
    --from-file=KAGENT_OWNER_PASSWORD="$tmp/KAGENT_OWNER_PASSWORD" \
    --from-file=KAGENT_READWRITE_PASSWORD="$tmp/KAGENT_READWRITE_PASSWORD" \
    --from-file=SUBSTRATE_OWNER_PASSWORD="$tmp/SUBSTRATE_OWNER_PASSWORD" \
    --from-file=SUBSTRATE_READWRITE_PASSWORD="$tmp/SUBSTRATE_READWRITE_PASSWORD"
  log "made postgres-credentials"
fi

# Connection strings, rebuilt from those passwords. Hex passwords are safe in a
# URL. The development database has no TLS.
secret_value() { kubectl -n kagent get secret postgres-credentials -o jsonpath="{.data.$1}" | base64 --decode; }
host="kagent-postgresql.kagent.svc:5432/kagent?sslmode=disable"
conn() { # NAMESPACE SECRET KEY USER PASSWORD_KEY
  printf 'postgresql://%s:%s@%s' "$4" "$(secret_value "$5")" "$host" > "$tmp/conn"
  kubectl -n "$1" create secret generic "$2" --from-file="$3=$tmp/conn" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}
conn kagent    kagent-postgres-owner        ownerConnectionString     kagent_owner_user          KAGENT_OWNER_PASSWORD
conn kagent    kagent-postgres-readwrite    readWriteConnectionString kagent_readwrite_user      KAGENT_READWRITE_PASSWORD
conn ate-system substrate-postgres-owner     ownerConnectionString     substrate_owner_user       SUBSTRATE_OWNER_PASSWORD
conn ate-system substrate-postgres-readwrite readWriteConnectionString substrate_readwrite_user   SUBSTRATE_READWRITE_PASSWORD
log "connection secrets written"

# ego's OTLP bearer token: made once, never replaced (clients hold it). Read it
# with the command in releases/ego.yaml. x-ray makes its own admin token on its
# first start (releases/xray.yaml).
if have ego ego-otlp-token; then
  log "ego-otlp-token exists"
else
  openssl rand -hex 32 | tr -d '\n' > "$tmp/otlp"
  kubectl -n ego create secret generic ego-otlp-token --from-file=OTLP_TOKEN="$tmp/otlp"
  log "made ego-otlp-token"
fi
# The same token for the leader, and for the egress gateway that adds it to a
# spot's traces. Without it alwayson calls no model.
for ns in alwayson ax-system; do
  kubectl -n ego get secret ego-otlp-token -o json \
    | jq --arg ns "$ns" '{apiVersion, kind, type, data, metadata: {name: "alwayson-ego", namespace: $ns, labels: {"ax.io/credential": "true"}}}' \
    | kubectl apply -f - >/dev/null
done

# AX's database password: made once, for the same reason as the ones above.
if have ax-system ax-postgres; then
  log "ax-postgres exists"
else
  openssl rand -hex 24 | tr -d '\n' > "$tmp/ax"
  kubectl -n ax-system create secret generic ax-postgres --from-file=password="$tmp/ax"
  log "made ax-postgres"
fi

# TLS for the gateway inside the cluster, and the egress gateway's bundle that
# trusts it (releases/agentgateway.yaml, releases/substrate.yaml). Made once.
ns agentgateway-system
if have agentgateway-system agentgateway-https && kubectl -n ate-system get configmap egress-ca-bundle >/dev/null 2>&1; then
  log "agentgateway-https exists"
else
  host=agentgateway-external.agentgateway-system.svc.cluster.local
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 -subj "/CN=abox gateway CA" \
    -keyout "$tmp/ca.key" -out "$tmp/gw-ca.crt" 2>/dev/null
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=abox gateway" \
    -keyout "$tmp/gw.key" -out "$tmp/gw.csr" 2>/dev/null
  printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "$host" > "$tmp/ext"
  openssl x509 -req -in "$tmp/gw.csr" -CA "$tmp/gw-ca.crt" -CAkey "$tmp/ca.key" -CAcreateserial -days 825 \
    -extfile "$tmp/ext" -out "$tmp/gw.crt" 2>/dev/null
  kubectl -n agentgateway-system create secret tls agentgateway-https --cert="$tmp/gw.crt" --key="$tmp/gw.key" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  roots=/etc/ssl/certs/ca-certificates.crt
  [ -r "$roots" ] || roots=/etc/ssl/cert.pem
  cat "$roots" "$tmp/gw-ca.crt" > "$tmp/ca-certificates.crt"
  kubectl -n ate-system create configmap egress-ca-bundle --from-file=ca-certificates.crt="$tmp/ca-certificates.crt" \
    --dry-run=client -o yaml | kubectl apply --server-side -f - >/dev/null
  log "made the gateway certificate and egress-ca-bundle"
fi

# The model key the default agents use.
if [ -n "${OPENAI_API_KEY:-}" ]; then
  printf '%s' "$OPENAI_API_KEY" > "$tmp/openai"
  kubectl -n kagent create secret generic kagent-openai \
    --from-file=OPENAI_API_KEY="$tmp/openai" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  log "kagent-openai set from OPENAI_API_KEY"
elif ! have kagent kagent-openai; then
  printf 'unset' > "$tmp/openai"
  kubectl -n kagent create secret generic kagent-openai --from-file=OPENAI_API_KEY="$tmp/openai"
  log "WARNING: OPENAI_API_KEY is not set; kagent-openai holds a placeholder and agents cannot answer"
  log "         export OPENAI_API_KEY=... and run 'make seed' again"
fi

# alwayson (alwayson/): one Secret per key, read by the Deployment through
# envFrom and by the actor's egress policy. Replaced when the variable is set.
alwayson_secret() { # secret key
  if [ -n "${!2:-}" ]; then
    printf '%s' "${!2}" > "$tmp/v"
    kubectl -n alwayson create secret generic "$1" --from-file="$2=$tmp/v" \
      --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    log "$1 set from $2"
  elif ! have alwayson "$1"; then
    printf 'unset' > "$tmp/v"
    kubectl -n alwayson create secret generic "$1" --from-file="$2=$tmp/v"
    log "WARNING: $2 is not set; $1 holds a placeholder"
  fi
}
alwayson_secret alwayson-gemini GEMINI_API_KEY
alwayson_secret alwayson-xray   MCP_XRAY_TOKEN
alwayson_secret alwayson-github GITHUB_PERSONAL_ACCESS_TOKEN
# Optional: the video call (alwayson/chart/values.yaml, avatar).
if [ -n "${RUNWAYML_API_SECRET:-}" ]; then
  alwayson_secret alwayson-runway RUNWAYML_API_SECRET
fi

# ego's judge reads the same model key (releases/ego.yaml).
kubectl -n alwayson get secret alwayson-gemini -o json \
  | jq '{apiVersion, kind, type, data, metadata: {name: "ego-judge", namespace: "ego"}}' \
  | kubectl apply -f - >/dev/null

# The keys the egress gateway adds for the alwayson AX Task: copies in
# ax-system, labelled so Substrate may hand them out.
for s in alwayson-gemini alwayson-github; do
  kubectl -n alwayson get secret "$s" -o json \
    | jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: "ax-system", labels: {"ax.io/credential": "true"}}}' \
    | kubectl apply -f - >/dev/null
done
if ! have ax-system alwayson-ate-xray; then
  printf 'unset' > "$tmp/ate-xray"
  kubectl -n ax-system create secret generic alwayson-ate-xray --from-file=MCP_XRAY_TOKEN="$tmp/ate-xray" >/dev/null
  kubectl -n ax-system label secret alwayson-ate-xray ax.io/credential=true >/dev/null
fi

# The key sub-agents use on Temporal's gateway route (releases/temporal.yaml):
# the gateway checks it, the egress gateway adds it to a sub-agent's calls.
if have temporal temporal-agent-keys && have ax-system alwayson-temporal; then
  log "temporal-agent-keys exists"
else
  openssl rand -hex 32 | tr -d '\n' > "$tmp/temporal"
  kubectl -n temporal create secret generic temporal-agent-keys --from-file=alwayson-agent="$tmp/temporal" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n ax-system create secret generic alwayson-temporal --from-file=TEMPORAL_API_KEY="$tmp/temporal" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n ax-system label --overwrite secret alwayson-temporal ax.io/credential=true >/dev/null
  log "made temporal-agent-keys"
fi

# The messenger (releases/matrix.yaml). The server's config makes the user
# "operator" and registers two application services at start: the leader
# (@alwayson, token in alwayson/alwayson-matrix) and the spots (@spot-*, token
# in ax-system/alwayson-matrix-spots, which the egress gateway adds to a spot's
# calls). The spots' token cannot act as the leader or the operator.
# The first user becomes the server's admin and sits in #admins for good, so it
# is "keeper", whose password is kept nowhere: the operator sees only the
# agent's rooms. Tokens that exist are kept.
keep() { # namespace secret key file
  have "$1" "$2" && kubectl -n "$1" get secret "$2" -o go-template="{{index .data \"$3\"}}" | base64 -d > "$4" && [ -s "$4" ]
}
if have matrix matrix-config && have alwayson alwayson-matrix && have ax-system alwayson-matrix-spots; then
  log "matrix-config exists"
else
  keep alwayson alwayson-matrix as-token "$tmp/as-token" || openssl rand -hex 32 | tr -d '\n' > "$tmp/as-token"
  keep alwayson alwayson-matrix operator-password "$tmp/operator-password" || openssl rand -hex 16 | tr -d '\n' > "$tmp/operator-password"
  keep ax-system alwayson-matrix-spots MATRIX_TOKEN "$tmp/spots-token" || openssl rand -hex 32 | tr -d '\n' > "$tmp/spots-token"
  cat > "$tmp/continuwuity.toml" <<TOML
[global]
server_name = "abox.local"
database_path = "/var/lib/continuwuity"
address = ["0.0.0.0"]
port = 6167
allow_federation = false
trusted_servers = []
allow_registration = false
allow_announcements_check = false
new_user_displayname_suffix = ""
admin_execute_errors_ignore = true
admin_execute = [
  "users create-user keeper $(openssl rand -hex 32)",
  "users create-user operator $(cat "$tmp/operator-password")",
  '''appservices register
\`\`\`
id: alwayson
url: null
as_token: $(cat "$tmp/as-token")
hs_token: $(openssl rand -hex 32)
sender_localpart: alwayson
rate_limited: false
namespaces:
  users:
    - {exclusive: true, regex: '@alwayson:abox\.local'}
  aliases:
    - {exclusive: true, regex: '#(alwayson|job-.*|bus-.*):abox\.local'}
  rooms: []
\`\`\`''',
  '''appservices register
\`\`\`
id: alwayson-spots
url: null
as_token: $(cat "$tmp/spots-token")
hs_token: $(openssl rand -hex 32)
sender_localpart: spot-bus
rate_limited: false
namespaces:
  users:
    - {exclusive: true, regex: '@spot-.*:abox\.local'}
  aliases: []
  rooms: []
\`\`\`''',
]
TOML
  kubectl -n matrix create secret generic matrix-config --from-file=continuwuity.toml="$tmp/continuwuity.toml" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n alwayson create secret generic alwayson-matrix --from-file=as-token="$tmp/as-token" \
    --from-file=operator-password="$tmp/operator-password" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n ax-system create secret generic alwayson-matrix-spots --from-file=MATRIX_TOKEN="$tmp/spots-token" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n ax-system label --overwrite secret alwayson-matrix-spots ax.io/credential=true >/dev/null
  # A running server reads its config only at start.
  kubectl -n matrix delete pod continuwuity-0 --ignore-not-found >/dev/null
  log "made matrix-config"
fi

# Claude without an API key (Anthropic Workload Identity Federation). The signing
# key and the ids stay on this machine, outside the repository:
#   $IDENTITY/key.pem   P-256, made here; register its public half at Anthropic
#   $IDENTITY/ids.env   ANTHROPIC_RULE, ANTHROPIC_ORG, ANTHROPIC_ACCOUNT, ANTHROPIC_WORKSPACE
# The leader trades the key for short-lived access tokens and keeps the current
# one in ax-system/alwayson-anthropic, which the spots' egress gateway adds.
IDENTITY="${ALWAYSON_IDENTITY:-/workspaces/.alwayson-identity}"
if [ ! -s "$IDENTITY/key.pem" ]; then
  ( umask 077; mkdir -p "$IDENTITY"
    openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$IDENTITY/key.pem" )
  log "WARNING: made a new identity key: register its public half at Anthropic"
fi
kubectl -n alwayson create secret generic alwayson-identity --from-file=key.pem="$IDENTITY/key.pem" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
if [ -s "$IDENTITY/ids.env" ]; then
  kubectl -n alwayson create configmap alwayson-anthropic --from-env-file="$IDENTITY/ids.env" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
else
  log "WARNING: $IDENTITY/ids.env is missing; alwayson cannot reach Claude"
fi
if ! have ax-system alwayson-anthropic; then
  printf 'unset' > "$tmp/anthropic"
  kubectl -n ax-system create secret generic alwayson-anthropic --from-file=ACCESS_TOKEN="$tmp/anthropic" >/dev/null
  kubectl -n ax-system label secret alwayson-anthropic ax.io/credential=true >/dev/null
fi

log "done"
