# ==========================================
# Construct KinD cluster
# ==========================================
resource "kind_cluster" "this" {
  name           = var.cluster_name
  wait_for_ready = true
  # kagent 1.0 runs on Agent Substrate, which needs the PodCertificateRequest
  # and ClusterTrustBundle APIs, GA from Kubernetes 1.37.
  node_image = var.kind_node_image
  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"
    # Kubelet pulls images one at a time by default. kagent + Agent Substrate
    # bring several hundred MB of images that start together, and whichever
    # workload is last in the queue can miss its readiness deadline. Upstream's
    # kind script sets the same on every node.
    node {
      role = "control-plane"
      kubeadm_config_patches = [<<-EOT
        kind: KubeletConfiguration
        serializeImagePulls: false
        maxParallelImagePulls: 4
      EOT
      ]
    }
    node {
      role = "worker"
      kubeadm_config_patches = [<<-EOT
        kind: KubeletConfiguration
        serializeImagePulls: false
        maxParallelImagePulls: 4
      EOT
      ]
    }
    node {
      role = "worker"
      kubeadm_config_patches = [<<-EOT
        kind: KubeletConfiguration
        serializeImagePulls: false
        maxParallelImagePulls: 4
      EOT
      ]
    }
    # kube-proxy runs in kind's default (iptables) mode, which is what Agent
    # Substrate is built and tested on. This cluster used to set ipvs.
  }
}

