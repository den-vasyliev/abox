variable "cluster_name" {
  description = "Cluster Name"
  type        = string
  default     = "abox"
}

variable "oci_registry" {
  description = "OCI registry base URL"
  type        = string
  default     = "oci://ghcr.io/den-vasyliev/abox"
}

variable "releases_artifact" {
  description = "OCI repository holding the releases artifact, under var.oci_registry"
  type        = string
  # main publishes to "releases". A v* tag cut from a feature branch would land
  # in that same stream -- the RSIP filter has limit 1, so the newest tag from
  # any branch would win and a cluster bootstrapped from main would get that
  # branch's bundle. .github/workflows/flux-push.yaml derives the name per
  # branch; a feature branch sets this to match.
  #
  # THIS BRANCH (kagent-1.0) follows its own stream so that a plain `make run`
  # installs its bundle. When it is merged to main, set this back to
  # "releases" and pin releases_filter to main's first release of this content.
  default = "releases-kagent-1.0"
}

variable "releases_version" {
  description = "Default tag for releases OCI artifact bootstrap"
  type        = string
  default     = "0.1.0"
}

variable "flux_operator_version" {
  description = "flux-operator Helm chart version. Unset in the module defaults, which floats to latest."
  type        = string
  default     = "0.64.0"
}

variable "bootstrap_revision" {
  description = "Bump to force the flux-operator bootstrap Job to re-run without an input change"
  type        = number
  default     = 1
}

variable "kind_node_image" {
  description = "kind node image. kagent 1.0 / Agent Substrate need Kubernetes 1.37 or later (PodCertificateRequest, ClusterTrustBundle GA); kind v0.32 or later."
  type        = string
  default     = "kindest/node:v1.37.0"
}

variable "releases_filter" {
  description = "Regex of the releases artifact tags the cluster may follow (limit 1, newest wins). Main is pinned to its own last release; a feature branch has its own artifact repository (see releases_artifact) and sets this to ^\\d+\\.\\d+\\.\\d+$."
  type        = string
  # THIS BRANCH: its own artifact repository holds only its own releases, so any
  # clean semver tag is fine. On main this was pinned to "^0\\.6\\.5$" because
  # the shared "releases" repository also holds tags cut from other branches.
  default = "^\\d+\\.\\d+\\.\\d+$"
}
