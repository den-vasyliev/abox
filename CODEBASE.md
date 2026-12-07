# CODEBASE.md

Ground truth for the abox repository. Covers architecture, component roles, conventions, and forbidden patterns.

---

## What this repo is

abox is a **local AI infrastructure sandbox**. A single `make run` provisions a KinD cluster and reconciles a full AI stack via Flux GitOps. There is no application code — the repo is entirely Kubernetes manifests, OpenTofu, and shell scripts.

---

## Tech Stack

| Layer | Tech | Version |
|---|---|---|
| Cluster | KinD, node image Kubernetes 1.37 (Agent Substrate needs `PodCertificateRequest` and `ClusterTrustBundle`, GA in 1.37) | latest |
| GitOps operator | Flux CD (Flux Operator 0.64 + FluxInstance) | 2.x (latest, 2.10 at the time of writing) |
| Infrastructure as code | OpenTofu | latest |
| AI gateway | agentgateway (project's own chart stream, cr.agentgateway.dev) | 1.8.1 |
| Agent runtime | kagent (runs every agent on Agent Substrate) | 1.0.1 |
| Agent sandbox runtime | Agent Substrate (gVisor sandboxes, snapshots idle agents) | 1.0.1 |
| Gateway API | gateway-api (experimental channel) | v1.6.2 |
| Task runtime | AX + AX Studio (google/ax; manifests in `releases/ax.yaml`, host side in `scripts/ax.sh`) | v0.4.0-rc.2 |
| Agent evaluation | ego (chart `oci://ghcr.io/triageagent-dev/charts/ego`) | 0.8.3 |
| Agent memory | x-ray (chart `oci://ghcr.io/triageagent-dev/charts/xray`) | 2.12.0 |
| OCI artifact store | GHCR | — |
| CI | GitHub Actions | — |

---

## Architecture

### Bootstrap flow

A single `tofu apply` produces a running cluster:

```
KinD cluster
  → module: flux-operator-bootstrap (bootstrap/, upstream controlplaneio-fluxcd module)
      → in-cluster Job: helm install flux-operator
      → apply FluxInstance (create-if-missing), wait for Ready
  → kubectl_manifest: RSIP          (polls ghcr.io/.../releases for semver tags)
  → kubectl_manifest: ResourceSet   (creates OCIRepository + 2 Kustomizations)
```

Flux is installed by the upstream
[`controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes`](https://github.com/controlplaneio-fluxcd/terraform-kubernetes-flux-operator-bootstrap)
module (v0.10.0). It applies resources with create-if-missing semantics and hands
off to Flux once Flux labels them, so re-applies never fight reconciliation. The
`FluxInstance` manifest lives at `bootstrap/flux-instance.yaml`.

Needs OpenTofu >= 1.11, helm/kubernetes providers >= 3.0 and the `tehcyx/kind` provider >= 0.13. The kind provider embeds kind: 0.11 embeds v0.31, which cannot start the Kubernetes 1.37 node image Agent Substrate needs (`kubeadm init` fails), 0.13 embeds v0.33.

The ResourceSet creates two Flux Kustomizations:

1. **`releases-crds`** — `path: ./crds` — installs CRDs, runs with `wait: true`
2. **`releases`** — `path: ./` — installs apps, `dependsOn: releases-crds`

This ordering is non-negotiable. Apps reference CRD types (GatewayClass, HelmRelease) that must exist before reconciliation.

### Gitless GitOps via OCI

There is no Git polling. The cluster reconciles from OCI artifacts:

```
make push → git tag v* → CI: flux push artifact → RSIP detects new tag → ResourceSet reconciles
```

The RSIP filter (`releases_filter` in `bootstrap/variables.tf`) is a regex over the artifact's tags with `limit: 1`. `main` pins it to its own last release, `^0\.6\.5$`, because older tags in the `releases` repository come from a feature branch. A feature branch publishes to its own `releases-<branch>` repository (`flux-push.yaml`) and a cluster built from it sets `releases_artifact` and `releases_filter=^\d+\.\d+\.\d+$` (see the README, "Testing a branch").

### Directory layout

```
bootstrap/           OpenTofu: cluster.tf, flux.tf, providers.tf, variables.tf
releases/
  crds/              CRD HelmReleases (must reconcile before releases/)
    gateway-api-crds.yaml
    agentgateway-crds.yaml
    substrate-crds.yaml
    kagent-crds.yaml
    kustomization.yaml
  agentgateway.yaml  agentgateway HelmRelease + Gateway resource
  kind-nodes.yaml    DaemonSet: proxy ARP/NDP on each kind node (Substrate needs it)
  substrate.yaml     Substrate: podcert controller, dev PostgreSQL, atelet, substrate
  kagent.yaml        kagent HelmRelease + HTTPRoute + ReferenceGrant
  ego.yaml           ego (agent evaluation) + the HelmRepository for the project's charts
  xray.yaml          x-ray (agent memory)
  kustomization.yaml
alwayson/            alwayson agent, not reconciled by Flux (make alwayson, make alwayson-actor)
  image/             Dockerfile: alwayson + github-mcp-server + kubernetes-mcp-server
  standalone/        Deployment, Service, read-only RBAC (kustomize)
  substrate/         ActorTemplate, egress policy, WorkerPool, RBAC, deploy.sh
scripts/
  setup.sh           Called by make run
  seed.sh            Called by setup.sh and make seed: CA/JWT pools, DB passwords, model key
.github/
  workflows/
    flux-push.yaml   Publishes releases/ as OCI artifact on v* tags
```

### Component roles

| Component | Namespace | What it does |
|---|---|---|
| agentgateway | `agentgateway-system` | Gateway API controller; handles AI/MCP-aware routing |
| Gateway `agentgateway-external` | `agentgateway-system` | Single ingress point, port 80, allows routes from all namespaces |
| Agent Substrate | `ate-system`, `podcertificate-controller-system` | Sandboxed runtime for agents: API server, controller, router, atelet, pod certificate controller |
| kagent-postgresql | `kagent` | Development PostgreSQL shared by kagent and Substrate (one database, one schema each) |
| kagent | `kagent` | AI agent runtime; gRPC API on `:8083` (not routed through the gateway), UI on `:8080`; `kagent-default` WorkerPool and Harnesses |
| HTTPRoute `kagent` | `kagent` | Routes `/` → kagent UI |
| ego | `ego` | Evaluates agents from OTLP traces; UI on `:8001` (port-forward), OTLP on `:4317`/`:4318` with a bearer token |
| x-ray | `xray` | Agent memory (MemoryCell CRDs) in token mode (`serve-snapshots -store=cells -require-token`); MCP on `:80` (`/mcp`, `/mcp/admin`, `/mcp/t/<tenant>`) and the graph viewer at `/ui` (empty until a `mental_map` cell registers a map), every route needs an agent token except `/healthz` and `/login`; HTTPRoute `xray` on host `xray.localtest.me` |
| ReferenceGrant `kagent` | `kagent` | Allows the HTTPRoute to reference the gateway in a different namespace |
| `kind-node-sysctls` DaemonSet | `kube-system` | Sets proxy ARP/NDP on every kind node at every node start (Substrate needs it) |

---

## Conventions

### Adding a new component

1. **CRDs go in `releases/crds/`** as a HelmRelease. Use `install.crds: CreateReplace`.
2. **Apps go in `releases/`** as a HelmRelease. Add `dependsOn: [name: <crd-release>, namespace: <ns>]`. Exception: a chart that installs its own CRDs (x-ray, `MemoryCell`) needs neither a CRD release nor the `dependsOn`.
3. **Namespaces** — define the Namespace resource in the same file as the HelmRelease (Flux handles ordering within a Kustomization).
4. **Cross-namespace routing** — always add a ReferenceGrant in the app's namespace when an HTTPRoute references the gateway.
5. All HelmReleases live in the component's own namespace, not `flux-system` (exception: OCIRepository sources stay in `flux-system`).

### Versioning

- Versions in HelmReleases must be explicit tags (`ref.tag`), never `latest`.
- When bumping a component version, update every tag in its file: for kagent that is the chart tag, `tag`, `controller.image.tag`, `ui.image.tag`, the label value in the post-renderer, and the worker image (`substrate` version) — and the CRD chart in `releases/crds/`. Charts of the project's own repository (ego, x-ray) take one `version` in a HelmRelease `chart.spec`.

### Releasing

`make push` bumps the patch version and pushes. The RSIP picks up the new tag within 5 minutes (poll interval).

---

## Forbidden Patterns

| Pattern | Why |
|---|---|
| `ref.tag: latest` in any HelmRelease | Non-reproducible; Flux won't detect updates |
| App HelmRelease without `dependsOn` pointing to its CRD release (charts that ship their own CRDs excepted) | CRD may not exist when app reconciles |
| HTTPRoute referencing a gateway in another namespace without ReferenceGrant | Route will be rejected by the gateway controller |
| Namespace resource only in `releases/crds/` when the app is in `releases/` | CRD kustomization runs in a separate reconcile; namespace may not exist when app installs |
| Patch version > 9 without bumping minor | RSIP uses lexicographic sort: `0.3.10` < `0.3.9` |
| `kubectl_manifest` replaced with `hashicorp/kubernetes` provider for RSIP/ResourceSet | `hashicorp/kubernetes` validates against CRD schema at plan time, breaking single-pass apply |
| Pushing without verifying `flux get all` shows Ready | Broken releases are published to GHCR and reconciled automatically |

---

## Key Design Decisions

**No github_token in Terraform** — Flux is bootstrapped via Helm charts, not `flux_bootstrap_git`. This avoids the need for a deploy key or PAT in OpenTofu state.

**`gavinbunney/kubectl` provider** — Used for RSIP and ResourceSet manifests because it skips CRD schema validation at plan time. This allows a single `tofu apply` to install Flux and immediately create Flux CRD instances.

**kagent's `+` build metadata** — Flux appends the artifact digest to the chart version (`1.0.1+<digest>`), and kagent's chart (no `appVersion`) copies it into `app.kubernetes.io/version` and into the controller and UI image tags, which Kubernetes and the image reference reject. `releases/kagent.yaml` therefore sets the image tags explicitly and rewrites the label with a post-renderer. Verified for 1.0.1 with `helm template` on a chart whose version carries a `+`. Re-check on every bump; keep both fixes until the chart sets `appVersion`.

**Secrets are not in Git** — `scripts/seed.sh` (run by `make run`, or `make seed`) creates the Substrate CA/JWT pools, the database passwords, the ego bearer token, the model key (`OPENAI_API_KEY`) and alwayson's keys (`GEMINI_API_KEY`, `MCP_XRAY_TOKEN`, `GITHUB_PERSONAL_ACCESS_TOKEN`). The pods wait for them and Flux retries. The database volume is initialised with those passwords on first start, so do not regenerate them for an existing cluster.

**agentgateway comes from the project's own chart stream** — `cr.agentgateway.dev`, not `ghcr.io/kgateway-dev`. Kubernetes 1.37 rejects every kgateway-dev CRD version checked (2.2.1 to 2.3.0-beta.1): the CEL rules of `AgentgatewayPolicy` exceed the cost budget by 16x. 1.8.1 is accepted (server-side dry-run on a 1.37 API server).

**ego and x-ray charts use a `HelmRepository`** — not an `OCIRepository` with a `chartRef`. Through `chartRef`, helm-controller names the chart version `X.Y.Z+<digest>` and the chart writes it into `helm.sh/chart` unchanged, which Kubernetes rejects. The repository path keeps the plain version. ego is a trial install (sign-in off). x-ray runs in token mode and creates its own admin token on first start; see the README.

**kind specifics for Agent Substrate** — Kubernetes 1.37 node image (no feature gates needed from 1.37), kind's default kube-proxy mode, parallel image pulls in the kubelet, and proxy ARP/NDP on every node (`releases/kind-nodes.yaml`, a DaemonSet because node sysctls reset when a node restarts). Taken from Agent Substrate's own `hack/create-kind-cluster.sh`.

**Gateway API CRDs inline** — `releases/crds/gateway-api-crds.yaml` pulls the experimental channel (v1.6.2) from the Gateway API repository with a `GitRepository` and a Kustomization; the earlier Helm chart held only v1.4.0. The experimental channel is required: agentgateway's informers need the `v1alpha2` TLSRoute and TCPRoute that only it serves. The header of that file has the details.

**Gateway listener allows all namespaces** — `allowedRoutes.namespaces.from: All` on the listener. This is intentional for a local sandbox — every new component can add an HTTPRoute without modifying the Gateway.
