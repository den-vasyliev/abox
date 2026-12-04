# abox

> One command. Full AI infrastructure.

`make run` gives you a local Kubernetes cluster with everything an AI project needs: an AI-aware API gateway, a sandboxed agent runtime, agent evaluation, and agent memory — ready to use.

## What's included

| Component | Role |
|---|---|
| **agentgateway 1.8.1** | AI-aware API gateway (Gateway API–native, MCP-aware) |
| **kagent 1.0.1** | Kubernetes-native AI agent framework; every agent runs on Agent Substrate |
| **Agent Substrate 1.0.1** | Sandboxed (gVisor) runtime that snapshots idle agents; PostgreSQL, object store and certificate controller included |
| **ego 0.8.3** | Evaluates agents from their OpenTelemetry traces (trial install: sign-in off, OTLP bearer token) |
| **x-ray 2.12.0** | Typed agent memory with recall: MemoryCell CRDs, search, MCP (trial install: sign-in off, MCP bearer token) |
| **Flux CD 2.x** (Flux Operator 0.64) | GitOps/GitLessOps operator — keeps the cluster in sync with OCI artifacts |
| **KinD** | Local Kubernetes 1.37 (1 control-plane + 2 workers). Any Kubernetes 1.37+ works |
| **cloud-provider-kind** | LoadBalancer support so gateway gets a real IP for local development |

## Quickstart

```bash
export OPENAI_API_KEY=...   # the default agents' model key (optional: without it agents start but cannot answer)
make run
```

That's it. Installs OpenTofu and k9s, provisions the cluster, bootstraps Flux, and reconciles all components. When it finishes:

```bash
kubectl get gateway,httproute -A        # gateway is up
kubectl get pods -n ate-system          # Agent Substrate is up
kubectl get pods -n ego -n xray         # ego and x-ray are up (UIs: kubectl -n ego port-forward svc/ego 8001:8001, kubectl -n xray port-forward svc/xray 8080:80)
kubectl get workerpools,harnesses -n kagent   # agent runtime is up
kubectl get svc -n agentgateway-system  # grab the LoadBalancer IP
```

Point your AI app at the gateway IP on port 80.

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
                              substrate (podcert, PostgreSQL, atelet, control plane)
                              kagent (agent runtime + HTTPRoute)
```

Everything after the cluster is **gitless GitOps via OCI**: no Git polling, no deploy keys. CI publishes `releases/` as an OCI artifact on every version tag. The cluster reconciles from that artifact automatically.

## Releasing

```bash
make push   # bumps patch version, tags, pushes → CI publishes OCI artifact → cluster reconciles
```

> **Note:** RSIP tag sorting is lexicographic. If the patch version would exceed 9, bump the minor instead: `git tag vX.Y+1.0`.

## Directory layout

| Path | Purpose |
|---|---|
| `bootstrap/` | OpenTofu: KinD + Flux bootstrap (operator, instance, RSIP, ResourceSet) |
| `bootstrap/flux-instance.yaml` | `FluxInstance` applied by the bootstrap Job |
| `releases/crds/` | CRD HelmReleases: gateway-api, agentgateway, substrate, kagent |
| `scripts/seed.sh` | Creates the Substrate CA/JWT pools, database passwords and model key as Secrets (`make seed`) |
| `releases/` | App HelmReleases + Gateway + HTTPRoutes |
| `scripts/setup.sh` | Full setup script (`make run`) |
| `.github/workflows/flux-push.yaml` | CI: publish `releases/` as OCI artifact on `v*` tags |

## Adding components

1. Put CRD charts in `releases/crds/` as HelmReleases.
2. Put app charts in `releases/` as HelmReleases.
3. Run `make push` — the cluster reconciles automatically.

The CRD kustomization runs first (`wait: true`), apps run after (`dependsOn: releases-crds`). This ordering is enforced by Flux and must be preserved.

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md).

## License

Apache 2.0 — see [LICENSE](./LICENSE).
