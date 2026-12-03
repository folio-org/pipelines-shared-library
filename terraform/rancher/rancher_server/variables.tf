variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "Rancher AWS region for S3 buckets"
}

variable "rancher_version" {
  type    = string
  default = "2.16.0"
  # The Rancher chart enforces a kubeVersion ceiling, so it must match the EKS version in terraform/rancher/cluster
  # (currently 1.37): 2.15.x requires < 1.37.0-0 (install fails on EKS 1.37), 2.16.x requires < 1.38.0-0.
  # SEQUENTIAL UPGRADE REQUIRED for an in-place upgrade — Rancher does not support skipping minor versions.
  # A fresh install on a new cluster (empty cattle-system) can go straight to the target version.
  description = "Rancher Helm chart version. Must be upgraded sequentially through each minor version."
}

variable "rancher_chart_repository" {
  type    = string
  default = "https://releases.rancher.com/server-charts/stable"
  # 2.16.0 is available on the stable channel (kubeVersion < 1.38.0-0), which supports EKS 1.37.
  description = "Rancher Helm chart repository URL."
}

variable "rancher_cluster_name" {
  type        = string
  default     = "rancher"
  description = "Rancher cluster name"
}

variable "root_domain" {
  type        = string
  default     = "ci.folio.org"
  description = "Root domain name for Route53"
}

variable "rancher_hostname" {
  type        = string
  default     = "rancher.ci.folio.org"
  description = "Rancher hostname"
}

variable "rancher_token_key" {
  type        = string
  description = "Rancher token key"
}

variable "kubecost_licence_key" {
  type        = string
  description = "Apply business or enterprise product license key"
}

variable "aws_kubecost_access_key_id" {
  type        = string
  description = "ACCESS KEY ID for Kubecost user"
}

variable "aws_kubecost_secret_access_key" {
  type        = string
  description = "SECRET KEY ID for Kubecost user"
}

# Set name of parameter if want to deploy Opensearch Dashboard (ex. folio-opensearch). Left empty "" if not deploy
variable "opensearch_shared_name" {
  type        = string
  default     = "folio-opensearch"
  description = "Name of shared OpenSearch cluster"
}

# Set name of parameter if want to deploy Kafka UI (ex. folio-kafka). Left empty "" if not deploy
variable "kafka_shared_name" {
  type        = string
  default     = "folio-kafka"
  description = "Name of shared MSK cluster"
}