# abox

> One command. Full AI infrastructure.

`make run` gives you a local Kubernetes cluster with everything an AI project needs: an AI-aware API gateway, a sandboxed agent runtime, agent evaluation, and agent memory — ready to use.

## What's included

| Component | Role |
|---|---|
| **agentgateway 1.8.1** | AI-aware API gateway (Gateway API–native, MCP-aware) |
| **kagent 1.0.1** | Kubernetes-native AI agent framework; every agent runs on Agent Substrate |
| **Agent Substrate 1.0.1** | Sandboxed (gVisor) runtime that snapshots idle agents; PostgreSQL, object store and certificate controller included |
| **AX v0.4.0-rc.2 + AX Studio** | Runs tasks in their own sandboxes on Agent Substrate; Studio is the web UI on the host |
| **ego 0.8.3** | Evaluates agents from their OpenTelemetry traces (trial install: sign-in off, OTLP bearer token) |
| **x-ray 2.12.0** | Typed agent memory with recall: MemoryCell CRDs, search, MCP. Token mode: every route needs an agent token; reached through the gateway |
| **Flux CD 2.x** (Flux Operator 0.64) | GitOps/GitLessOps operator — keeps the cluster in sync with OCI artifacts |
| **KinD** | Local Kubernetes 1.37 (1 control-plane + 2 workers). Any Kubernetes 1.37+ works |
| **cloud-provider-kind** | LoadBalancer support so gateway gets a real IP for local development |

## Quickstart

```bash
export OPENAI_API_KEY=...   # the default agents' model key (optional: without it agents start but cannot answer)
make run
```

That's it. Installs OpenTofu, kind and k9s (each only if missing), provisions the cluster, bootstraps Flux, creates the secrets the stack needs (`scripts/seed.sh`), and Flux reconciles all components. Plan on 10 to 15 minutes, mostly image pulls. It needs Docker, about 4 CPUs and 16 GB of memory. When it finishes:

```bash
kubectl get gateway,httproute -A              # gateway is up
kubectl get pods -n ate-system                # Agent Substrate is up
kubectl get workerpools,harnesses -n kagent   # agent runtime is up
kubectl get pods -n ego                       # ego is up
kubectl get pods -n xray                      # x-ray is up
kubectl get svc -n agentgateway-system        # grab the LoadBalancer IP
```

Point your AI app at the gateway IP on port 80: it routes to the kagent UI.

### Reaching the services

The kagent UI and x-ray are behind the gateway. The others are reached with `kubectl port-forward`:

| What | Command | Then open |
|---|---|---|
| kagent UI | `kubectl -n kagent port-forward svc/kagent-ui 8082:8080` | http://localhost:8082 |
| AX Studio | `make studio` (`make run` already starts it) | http://127.0.0.1:8080, or the forwarded port 8080 in a Codespace |
| kagent API (gRPC) | `kubectl -n kagent port-forward svc/kagent-controller 8083:8083` | `localhost:8083` |
| ego | `kubectl -n ego port-forward svc/ego 8001:8001` | http://localhost:8001 |
| x-ray (MCP and viewer) | none, it is behind the gateway | MCP at `http://xray.localtest.me/mcp` with `Authorization: Bearer <token>`; the graph viewer at `/ui` after signing in at `/login` with a token. The name resolves to 127.0.0.1; if the gateway is not on localhost:80, send `Host: xray.localtest.me` to the gateway address. The viewer says "Failed to load graph: HTTP 404" until a map is registered, and a fresh install has none |

ego is a trial install: sign-in is off, so everyone who can reach it is an admin. Do not expose it beyond a port-forward. x-ray answers only with an agent token (see below), but the local gateway is plain HTTP, so the token travels in clear text: keep it on one machine.

### Tokens and the model key

`make run` creates the secrets; nothing secret is in this repository.

```bash
# ego: bearer token for OTLP pushes to ego.ego.svc:4318 (HTTP) or :4317 (gRPC)
kubectl -n ego get secret ego-otlp-token -o jsonpath='{.data.OTLP_TOKEN}' | base64 -d
```

x-ray creates its own `admin` agent on first start and prints the token once to its log. Use it as a bearer token on `/mcp/admin` to create tenants and agents with their own tokens:

```bash
kubectl -n xray logs deploy/xray -c xray | grep -A4 'X-Ray: no working admin'
```

Only the token's hash is stored, so a lost token cannot be shown again.

Without `OPENAI_API_KEY` the default agents start with a placeholder key and cannot answer. To set it later:

```bash
export OPENAI_API_KEY=...
make seed                                   # replaces the kagent-openai Secret; existing pools, passwords and tokens are kept
kubectl -n kagent rollout restart deploy    # pods read the key when they start
```

`make seed` is safe to run again: CA pools, database passwords and tokens that exist are never regenerated, because the database volume and the issued identities depend on them.

### AX and AX Studio

AX runs in the cluster (`releases/ax.yaml`, namespace `ax-system`); the `ax` CLI and AX Studio run on your machine. Two things do not work out of the box with an existing cluster like this one:

- **Studio only looks for a cluster of its own, `ax-local`.** It has no setting for another one ([support for other clusters was removed](https://github.com/agentexecutor/studio/pull/28)), so started by itself it offers "Set up AX" and would create a second cluster. `scripts/ax.sh` starts it with `--ax-bin ~/.ax/bin/ax-abox`, a wrapper that answers `ax local status` with the `abox` cluster and refuses `local start`, `stop` and `delete`. Start Studio with `make studio`, not with `ax-studio` or `ax studio`.
- **`ax install` fails here** with `container "atenet-router" not found`: it expects Substrate's Envoy router, and this cluster runs the agentgateway one. Do not run it. Flux installs the AX server from `releases/ax.yaml`, and the access it needs is in `releases/substrate.yaml`.

The CLI needs nothing special: `ax --context kind-abox get tasks`. On the **Local cluster** page Studio shows the cluster as `abox`.

## How it works

```
make run  →  scripts/setup.sh
  → tofu apply (bootstrap/)
      → KinD cluster
      → Flux Operator + FluxInstance   via the upstream flux-operator-bootstrap module
      → ResourceSetInputProvider   polls oci://ghcr.io/den-vasyliev/abox/releases
      → ResourceSet                creates OCIRepository + 2 Kustomizations
          → releases/crds/    gateway-api-crds, agentgateway-crds, substrate-crds, kagent-crds
          → releases/         agentgateway (Gateway + GatewayClass)
                              kind-nodes (proxy ARP/NDP on every node)
                              substrate (podcert, PostgreSQL, atelet, control plane)
                              kagent (agent runtime + HTTPRoute)
                              ego, xray, ax
  → scripts/seed.sh            CA/JWT pools, database passwords, tokens, model key (Secrets)
  → scripts/ax.sh              AX CLI and AX Studio on the host
```

`seed.sh` runs right after `tofu apply`. The releases need its Secrets: a pod that starts before they exist waits, and Flux keeps retrying.

Everything after the cluster is **gitless GitOps via OCI**: no Git polling, no deploy keys. CI publishes `releases/` as an OCI artifact on every version tag. The cluster reconciles from that artifact automatically.

## Releasing

```bash
make push   # bumps patch version, tags, pushes → CI publishes OCI artifact → cluster reconciles
```

> **Note:** RSIP tag sorting is lexicographic. If the patch version would exceed 9, bump the minor instead: `git tag vX.Y+1.0`.

> **Note:** `main`'s RSIP filter is pinned to its own last release (`releases_filter` in `bootstrap/variables.tf`, default `^0\.6\.5$`). A new `main` release is not followed until that filter is widened or moved to the new version.

### Testing a branch (for example in a Codespace)

A `v*` tag cut on a branch other than `main` is published to its own artifact repository, `releases-<branch>` (see `.github/workflows/flux-push.yaml`), so it never reaches clusters built from `main`. To bring a cluster up from it:

```bash
git tag v1.0.0 && git push origin <branch> v1.0.0     # CI publishes oci://ghcr.io/<owner>/abox/releases-<branch>:1.0.0
TF_VAR_releases_artifact=releases-<branch> \
TF_VAR_releases_filter='^\d+\.\d+\.\d+$' make run
```

In a GitHub Codespace use at least the 4-core / 16 GB machine. If image pulls time out, run `make fix-egress` (nested Docker on Codespaces can drop egress from the kind network).

## Directory layout

| Path | Purpose |
|---|---|
| `bootstrap/` | OpenTofu: KinD + Flux bootstrap (operator, instance, RSIP, ResourceSet) |
| `bootstrap/flux-instance.yaml` | `FluxInstance` applied by the bootstrap Job |
| `releases/crds/` | CRD HelmReleases: gateway-api, agentgateway, substrate, kagent |
| `releases/` | App HelmReleases (agentgateway, substrate, kagent, ego, xray, ax) + Gateway + HTTPRoute + the kind node DaemonSet |
| `scripts/setup.sh` | Full setup script (`make run`) |
| `scripts/seed.sh` | Creates the Substrate CA/JWT pools, database passwords, the ego token and the model key as Secrets (`make seed`) |
| `scripts/ax.sh` | Installs the AX CLI and AX Studio and starts Studio (`make studio`) |
| `scripts/fix-egress.sh` | Repairs nested-Docker egress on Codespaces (`make fix-egress`) |
| `alwayson/` | The alwayson agent as a Deployment or an Agent Substrate actor (image and Helm chart; installed by `releases/alwayson.yaml`) |
| `.github/workflows/flux-push.yaml` | CI: publish `releases/` as OCI artifact on `v*` tags |

## alwayson

[alwayson](https://github.com/triageagent-dev/alwayson) watches the cluster's Warning Events, keeps issues in
x-ray memory and serves a UI and an MCP server on port 8090. Flux installs the chart `alwayson/chart` from
`ghcr.io/triageagent-dev/charts` (`releases/alwayson.yaml`), which runs it twice:

| | Runs as | x-ray |
|---|---|---|
| **Pod** | Deployment `alwayson/alwayson` | in-cluster, tenant `alwayson`, key in the pod |
| **ATE agent** | AX Task `alwayson` (listed in AX Studio) | `https://agentgateway-external.agentgateway-system.svc.cluster.local`, tenant `alwayson-ate`; the egress gateway adds the key, the task never holds it |

```bash
XRAY_ADMIN_TOKEN=xat_... make alwayson-xray   # once per cluster: both x-ray keys
kubectl -n alwayson port-forward svc/alwayson 8090
```

x-ray prints its admin token once, at its first start. `GEMINI_API_KEY` and `GITHUB_PERSONAL_ACCESS_TOKEN` are
read by `make seed`; unset ones get a placeholder. The task is given a token of ServiceAccount
`alwayson/alwayson-actor` (read-only) as an environment value, because an actor cannot mount one.
`make alwayson-publish` builds and pushes the image and the chart.

### Troubleshooting Kubernetes API access through AX egress

The bundled alwayson Actor uses TLS passthrough for the Kubernetes API and
receives a read-only ServiceAccount token. If you instead configure a custom
AX Gateway to inject that token into HTTPS requests, the egress gateway must
terminate TLS and verify the upstream API server's certificate.

A request to `https://kubernetes.default.svc.cluster.local:443` can then fail
with HTTP 503 and `invalid peer certificate: UnknownIssuer` in the
`atenet-egress` logs. The bundle created by `scripts/seed.sh` contains system
roots and the abox gateway CA, but not necessarily the Kubernetes API CA.

On a disposable abox cluster, an administrator can opt into trusting that
cluster's API CA:

1. Confirm the context is the intended abox cluster. Inspect the
   `atenet-egress` logs and confirm the certificate error.
2. Back up the `ca-certificates.crt` key in the
   `ate-system/egress-ca-bundle` ConfigMap. Obtain the public cluster CA
   from that cluster's `default/kube-root-ca.crt` ConfigMap; verify its
   identity and that it is the CA for the API server.
3. If the CA is not already present, append it to the existing PEM bundle,
   preserving all existing roots and other ConfigMap keys. Do not replace
   the bundle with the Kubernetes CA alone. Avoid concurrent ConfigMap edits.
4. Restart only the egress deployment to reload its mounted CA bundle:

   ```bash
   kubectl --context kind-abox -n ate-system rollout restart deployment/atenet-egress
   kubectl --context kind-abox -n ate-system rollout status deployment/atenet-egress
   ```

5. Retry the read-only Actor request and check existing gateway routes. If
   verification fails, restore the original bundle (without overwriting
   intervening changes) and restart the same deployment again.

In an AX v0.4.0-rc.2 lab this changed the API response from HTTP 503 to
HTTP 200 with credential injection enabled. See the
[experiment report](https://github.com/dstekanov/alwayson-agent/blob/6e37fc771898dcbbe67fa7bb5c7acad940c385f1/docs/lab04/tls-trust-actor-acceptance.md).

This is an opt-in trust change for a local development cluster. It affects
the shared egress gateway, not just one Actor. It does not grant Kubernetes
permissions; the injected credential still needs appropriately scoped RBAC.
Do not disable TLS verification or place the credential in the Task to work
around the certificate error. The default TLS passthrough configuration does
not require this change.

## Adding components

1. Put CRD charts in `releases/crds/` as HelmReleases (a chart that ships its own CRDs, like x-ray, needs no entry there).
2. Put app charts in `releases/` as HelmReleases.
3. Run `make push` — the cluster reconciles automatically.

A chart that needs a Secret nobody should commit gets it from `scripts/seed.sh`.

The CRD kustomization runs first (`wait: true`), apps run after (`dependsOn: releases-crds`). This ordering is enforced by Flux and must be preserved.

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md).

## License

Apache 2.0 — see [LICENSE](./LICENSE).
