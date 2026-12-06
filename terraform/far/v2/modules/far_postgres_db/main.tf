data "aws_eks_cluster" "this" {
  name = var.cluster_name
}

data "aws_subnet" "this" {
  id = tolist(data.aws_eks_cluster.this.vpc_config[0].subnet_ids)[0]
}

locals {
  helm_values = templatefile(
    "${path.module}/values.yaml.tmpl",
    {
      image_registry   = var.image_registry
      image_repository = var.image_repository
      image_tag        = var.image_tag
      image_digest     = var.image_digest
      db_user          = var.db_username
      db_name          = var.db_name
      auth_secret_name = kubernetes_secret_v1.auth.metadata[0].name
      max_connections  = var.db_max_connections
      pvc_name         = kubernetes_persistent_volume_claim_v1.postgres.metadata[0].name
    }
  )
}

resource "helm_release" "postgres" {
  name            = var.release_name
  namespace       = var.namespace_name
  repository      = var.helm_repository
  chart           = var.helm_chart
  version         = var.chart_version
  cleanup_on_fail = true
  values          = var.extra_helm_values == "" ? [local.helm_values] : [local.helm_values, var.extra_helm_values]

  atomic  = true
  timeout = var.helm_timeout
  wait    = true

  depends_on = [
    kubernetes_persistent_volume_claim_v1.postgres,
    kubernetes_secret_v1.app
  ]
}
