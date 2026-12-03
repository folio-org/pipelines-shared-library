terraform {
  # >= 1.10 is required for S3 native state locking (use_lockfile) in terraform.tf.
  required_version = ">=1.10.0"
  required_providers {
    aws = {
      source = "hashicorp/aws"
      # This module has no terraform-aws-modules/eks dependency, so unlike cluster/ (pinned to 5.x by
      # EKS module v20) it can run on the 6.x provider. Only data sources (eks cluster/auth, ssm parameters) are used.
      version = "~>6.0"
    }
    kubernetes = {
      source = "hashicorp/kubernetes"
      # Declared for the provider "kubernetes" block only: no kubernetes_* resources exist in this module.
      version = "~>3.0"
    }
    helm = {
      source = "hashicorp/helm"
      # Stay on 2.x (2.17 is the last 2.x). 3.x changes the schema: the provider "kubernetes" block and all
      # set {} blocks become attributes, so helm.tf / provider.tf need a migration and a test install first.
      version = "~>2.17"
    }
    rancher2 = {
      source = "rancher/rancher2"
      # Provider major version mirrors Rancher server minor version (from v13 onwards).
      # 15.x is the newest available and the closest match for Rancher 2.16 (no 16.x release yet).
      # Declared only for the provider "rancher2" block: no rancher2_* resources exist in this module.
      version = "~>15.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~>3.2"
    }
    local = {
      source  = "hashicorp/local"
      version = "~>2.5"
    }
  }
}
