terraform {
  required_version = ">=1.10.0"
  required_providers {
    aws = {
      source = "hashicorp/aws"
      # Must stay on 5.x: terraform-aws-modules/eks 20.x (locked at 20.37.2) requires ">= 5.95, < 6.0.0".
      # Moving to aws provider 6.x requires upgrading the EKS module to v21 first.
      version = ">= 5.95, < 6.0"
    }
    kubernetes = {
      source = "hashicorp/kubernetes"
      # 3.x exists but is a major upgrade; stay on 2.x until it is tested separately.
      version = "~>2.38"
    }
    helm = {
      source = "hashicorp/helm"
      # 3.x exists but changes the provider schema (kubernetes block / set blocks become attributes).
      # Stay on 2.x until the helm provider block and helm_release resources are migrated.
      version = "~>2.17"
    }
    elasticstack = {
      source  = "elastic/elasticstack"
      version = "~>0.3.3"
    }
    rancher2 = {
      source = "rancher/rancher2"
      # Provider major version mirrors Rancher server minor version (from v13 onwards).
      # v14.x is the correct provider for Rancher 2.14.x.
      # (v4.1.0 fails on 2.13+ with "Unknown schema type [rkeK8sSystemImage]" because
      # the v4 provider probes RKE1 schemas at init time, which 2.13+ no longer exposes.)
      version = "~>14.0"
    }
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~>1.14"
    }
  }
}
