# Folio helm charts catalog (v2).
# Served from Nexus, the same repository the pipelines use (Constants.FOLIO_HELM_V2_REPO_URL). It replaces the
# GitHub Pages catalog https://folio-org.github.io/folio-helm, which now redirects to dev.folio.org and answers 404,
# so Rancher could not download its index and the catalog never became active
# ("waiting for catalog (folio-helm) to be active: 404").
resource "rancher2_catalog_v2" "folio-helm-v2" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "folio-helm-v2"
  url        = "https://repository.folio.org/repository/folio-helm-v2"
}

# Folio service helm charts catalog
resource "rancher2_catalog_v2" "folio-helm-service" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "folio-helm-service"
  url        = "https://repository.folio.org/repository/helm-hosted"
}

# Elastic helm charts catalog (for Elasticsearch and Kibana)
resource "rancher2_catalog_v2" "elastic" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "elastic"
  url        = "https://helm.elastic.co"
}

# Bitnami helm charts catalog
resource "rancher2_catalog_v2" "bitnami" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "bitnami"
  url        = "https://charts.bitnami.com/bitnami"
}

# Wait for catalog to be ready
resource "time_sleep" "catalog_propagation" {
  count           = var.register_in_rancher ? 1 : 0
  create_duration = "30s"

  triggers = {
    bitnami_id = rancher2_catalog_v2.bitnami[0].id
    elastic_id = rancher2_catalog_v2.elastic[0].id
  }
}

# AWS ebs csi driver charts catalog
resource "rancher2_catalog_v2" "aws-ebs-csi-driver" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "aws-ebs-csi-driver"
  url        = "https://kubernetes-sigs.github.io/aws-ebs-csi-driver"
}

# Helm charts catalog
resource "rancher2_catalog_v2" "helm" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "helm"
  url        = "https://charts.helm.sh/stable"
}

# Helm incubator charts catalog
resource "rancher2_catalog_v2" "helm-incubator" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "helm-incubator"
  url        = "https://charts.helm.sh/incubator"
}

# Influx charts catalog
resource "rancher2_catalog_v2" "influx" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "influx"
  url        = "https://helm.influxdata.com"
}

# Grafana charts catalog
resource "rancher2_catalog_v2" "grafana" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "grafana"
  url        = "https://grafana.github.io/helm-charts"
}

# Runix charts catalog
resource "rancher2_catalog_v2" "runix" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "runix"
  url        = "https://helm.runix.net"
}

# Kubecost charts catalog
resource "rancher2_catalog_v2" "kubecost" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "cost-analyzer"
  url        = "https://kubecost.github.io/cost-analyzer"
}

# Provectus charts catalog, for Kafka_ui
resource "rancher2_catalog_v2" "provectus" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "provectus"
  url        = "https://provectus.github.io/kafka-ui-charts"
}

# Prometheus Community charts catalog, for prometheus (kube-prometheus-stack only, see monitoring.tf).
#
# Uses the OCI chart instead of https://prometheus-community.github.io/helm-charts. That HTTP repo publishes one
# index.yaml of ~6.9 MB, and the Rancher agent cuts catalog downloads at 5 MiB, so the repo never becomes active:
#   "failed to unmarshal .../index.yaml: yaml: line 134921: found unexpected end of stream"   (exactly 5 MiB in)
#   "waiting for catalog (prometheus-community) to be active: failed to parse response from ..."
# The index only grows, so retrying cannot help.
#
# An oci:// repo points at a single chart and has no index.yaml to download. Verified on folio-edev (Rancher 2.16)
# with a temporary ClusterRepo: state "active", chart kube-prometheus-stack listed with 1212 versions including the
# pinned 65.0.0 (monitoring.tf). Rancher reports the condition as "OCIDownloaded" for such repos, not "Downloaded".
# The catalog name stays "prometheus-community" so rancher2_app_v2.prometheus keeps its repo_name.
resource "rancher2_catalog_v2" "prometheus-community" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "prometheus-community"
  url        = "oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack"
}

# Kubernetes-sigs chart catalog, for metrics-server
resource "rancher2_catalog_v2" "metrics-server" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "metrics-server"
  url        = "https://kubernetes-sigs.github.io/metrics-server"
}

# Sorry Cypress charts catalog
resource "rancher2_catalog_v2" "sorry-cypress" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "sorry-cypress"
  url        = "https://sorry-cypress.github.io/charts"
}

# MockServer charts catalog
resource "rancher2_catalog_v2" "mock-server" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]
  count      = var.register_in_rancher ? 1 : 0
  cluster_id = rancher2_cluster_sync.this[0].id
  name       = "mock-server"
  url        = "http://www.mock-server.com"
}
