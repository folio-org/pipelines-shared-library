data "aws_caller_identity" "current" {}

data "aws_vpc" "this" {
  filter {
    name   = "tag:Name"
    values = [var.vpc_name]
  }
}

data "aws_subnets" "private" {
  filter {
    name   = "availability-zone"
    values = ["${var.aws_region}a", "${var.aws_region}b"]
  }
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.this.id]
  }
  tags = {
    Type : "private"
  }
}

# NAT gateway Elastic IPs: the source address of Jenkins / Rancher traffic that leaves its VPC for the public EKS
# endpoint. The EIPs belong to the network stacks (terraform/jenkins and the rancher VPC), so they are looked up by tag
# instead of hardcoded: a hardcoded /32 goes stale when a stack is recreated and the controller loses access to the API.
# The lookup fails the plan when no matching EIP exists, which is intended: Jenkins is a prerequisite of the clusters.
# The values are read on every plan, so after a network stack is recreated the cluster stacks need a re-apply.
data "aws_eip" "jenkins_nat" {
  filter {
    name   = "tag:Name"
    values = ["folio-jenkins-nat-eip"]
  }
}

data "aws_eip" "rancher_nat" {
  filter {
    name   = "tag:Name"
    values = ["folio-rancher-vpc-nat-eip"]
  }
}

locals {
  nat_egress_cidrs = [
    "${data.aws_eip.jenkins_nat.public_ip}/32",
    "${data.aws_eip.rancher_nat.public_ip}/32",
  ]

  # compact()/trimspace() so an empty or sloppy var.admin_users ("" or "a, b,") yields no bogus
  # "arn:...:user/" entry. A cluster applied with admin_users="" previously got exactly that in aws-auth
  # and no usable admins (folio-jenkins-agents, 2026-12-04).
  admin_users = compact([for user in split(",", var.admin_users) : trimspace(user)])

  # Admin users get an EKS access entry (API auth, survives aws-auth rewrites) in addition to the legacy
  # aws-auth mapping. The principal running Terraform is excluded: enable_cluster_creator_admin_permissions
  # already creates its entry, and EKS rejects a second entry for the same principal.
  admin_access_entries = {
    for user in local.admin_users : user => {
      principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${user}"
      policy_associations = {
        cluster_admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
    if "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${user}" != data.aws_caller_identity.current.arn
  }

  admin_users_map = [
    for user in local.admin_users : {
      userarn  = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${user}"
      username = user
      groups   = ["system:masters"]
    }
  ]
  testing_cluster  = "folio-testing"
  etesting_cluster = "folio-etesting"

  # ECR pull-through cache registry URL for registry.k8s.io
  # Used by Helm chart values to override the upstream registry.
  ecr_pull_through_cache_registry = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.aws_region}.amazonaws.com/ecr-pullthrough/k8s"

  # Registry host only (no path). Charts that render image as <registry>/<repository>
  # (e.g. the kube-state-metrics subchart) need registry and repository split.
  ecr_pull_through_cache_registry_host = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.aws_region}.amazonaws.com"

  # Define dedicated node groups for quality gate namespaces
  dedicated_node_groups = ["cicypress", "cikarate", "cypress"]

  # Determine if SES policy should be attached (only for edev and etesting clusters)
  ses_enabled_clusters = ["folio-edev", "folio-etesting"]
  should_attach_ses_policy = contains(local.ses_enabled_clusters, terraform.workspace)

  # Function to create dedicated node group configuration
  create_dedicated_node_group = {
    for group in local.dedicated_node_groups : "eks_node_group_${group}" => {
      name        = group
      description = "EKS managed node group for CI ${title(group)} env"
      ami_type    = "AL2023_x86_64_STANDARD"

      iam_role_additional_policies = merge(
        {
          AmazonSSMFullAccess = "arn:aws:iam::aws:policy/AmazonSSMFullAccess"
          S3BucketAccess      = aws_iam_policy.s3_bucket_access.arn
          ECRPullThroughCache = aws_iam_policy.ecr_pull_through_cache.arn
        },
        local.should_attach_ses_policy ? {
          SESEmailAccess = aws_iam_policy.ses_email_access.arn
        } : {}
      )

      capacity_type = var.eks_nodes_type
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 100
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
      instance_types = var.asg_instance_types

      enable_monitoring = false

      min_size     = 1
      max_size     = 7
      desired_size = 1

      taints = [
        {
          key    = "folio.org/qualitygate"
          value  = group
          effect = "NO_SCHEDULE"
        }
      ]

      labels = {
        "folio.org/qualitygate" = group
      }

      tags = merge(
        var.tags,
        {
          kubernetes_cluster = terraform.workspace
        }
      )

      # For future schedule https://registry.terraform.io/modules/terraform-aws-modules/eks/aws/latest/submodules/eks-managed-node-group#input_schedules
    }
  }
}

module "eks_cluster" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~>20.0"

  cluster_name      = terraform.workspace
  cluster_version   = "1.37"
  cluster_ip_family = "ipv4"

  # Private endpoint on: nodes and in-VPC / peered clients reach the API server without leaving AWS.
  # Public endpoint stays on for Jenkins / Rancher / engineers, but is restricted to the CIDR allow-list.
  cluster_endpoint_private_access      = var.cluster_endpoint_private_access
  cluster_endpoint_public_access       = var.cluster_endpoint_public_access
  cluster_endpoint_public_access_cidrs = distinct(concat(var.cluster_endpoint_public_access_cidrs, local.nat_egress_cidrs))

  vpc_id     = data.aws_vpc.this.id
  subnet_ids = data.aws_subnets.private.ids

  cluster_addons = {
    coredns = {
      most_recent = true
    }
    kube-proxy = {
      most_recent = true
    }
    vpc-cni = {
      most_recent                 = true
      before_compute              = true
      service_account_role_arn    = module.vpc_cni_irsa_role.iam_role_arn
      resolve_conflicts_on_update = "OVERWRITE"
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    aws-ebs-csi-driver = {
      most_recent                 = true
      service_account_role_arn    = module.ebs_csi_irsa_role.iam_role_arn
      resolve_conflicts_on_update = "OVERWRITE"
    }
    aws-efs-csi-driver = {
      most_recent              = true
      service_account_role_arn = module.efs_csi_irsa_role.iam_role_arn
    }
  }

  # Switch off cloudwatch log group
  create_cloudwatch_log_group = false
  cluster_enabled_log_types   = []

  # Authentication mode - using API_AND_CONFIG_MAP for easier migration
  authentication_mode = "API_AND_CONFIG_MAP"

  # Enable cluster creator admin permissions via access entries
  enable_cluster_creator_admin_permissions = true

  # Cluster-admin access entries for var.admin_users (see local.admin_access_entries)
  access_entries = local.admin_access_entries

  cluster_security_group_additional_rules = {
    ingress_nodes_ephemeral_ports_tcp = {
      description                = "Nodes on ephemeral ports"
      protocol                   = "tcp"
      from_port                  = 1025
      to_port                    = 65535
      type                       = "ingress"
      source_node_security_group = true
    }

    egress_nodes_ephemeral_ports_tcp = {
      description                = "To node 1025-65535"
      protocol                   = "tcp"
      from_port                  = 1025
      to_port                    = 65535
      type                       = "egress"
      source_node_security_group = true
    }

    # With the private endpoint on, clients inside the VPC (the Rancher server that registers the cluster, in-VPC
    # tooling) and in peered VPCs resolve the API hostname to the control-plane ENIs. Their traffic never takes the
    # public path, so the public allow-list (cluster_endpoint_public_access_cidrs) does not apply to it, and without
    # this rule it times out: "dial tcp 10.0.x.x:443: i/o timeout".
    ingress_vpc_cidrs_https = {
      description = "Kubernetes API from internal VPC CIDRs (Rancher, Jenkins via peering)"
      protocol    = "tcp"
      from_port   = 443
      to_port     = 443
      type        = "ingress"
      cidr_blocks = var.cluster_api_ingress_cidrs
    }
  }

  # Extend node-to-node security group rules
  node_security_group_additional_rules = {
    ingress_self_all = {
      description = "Node to node all ports/protocols"
      protocol    = "-1"
      from_port   = 0
      to_port     = 0
      type        = "ingress"
      self        = true
    }

    # Rancher 2.16 runs an aggregated API server (ext.cattle.io, service imperative-api-extension) on
    # port 6666 of the Rancher pods. The EKS control plane (cluster SG) calls it for APIService discovery;
    # without this rule the check times out, the APIService stays Unavailable (FailedDiscoveryCheck),
    # the UI shows "API Aggregation not ready" and the Rancher pods exit with
    # "kube-apiserver did not contact the rancher imperative api in time".
    # The module's recommended rules only open 443/4443/6443/8443/9443/10250 from the cluster SG.
    ingress_cluster_rancher_ext_api = {
      description                   = "Cluster API to node 6666/tcp Rancher imperative (ext.cattle.io) API"
      protocol                      = "tcp"
      from_port                     = 6666
      to_port                       = 6666
      type                          = "ingress"
      source_cluster_security_group = true
    }
  }

  eks_managed_node_groups = merge({
    eks_node_group = {
      name        = terraform.workspace
      description = "EKS managed node group"
      ami_type    = "AL2023_x86_64_STANDARD"

      capacity_type = var.eks_nodes_type
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 100
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
      instance_types = var.asg_instance_types

      enable_monitoring = false

      min_size     = var.eks_nodes_group_size.min_size
      max_size     = var.eks_nodes_group_size.max_size
      desired_size = var.eks_nodes_group_size.desired_size

      iam_role_additional_policies = merge(
        {
          AmazonSSMFullAccess = "arn:aws:iam::aws:policy/AmazonSSMFullAccess"
          S3BucketAccess      = aws_iam_policy.s3_bucket_access.arn
          ECRPullThroughCache = aws_iam_policy.ecr_pull_through_cache.arn
        },
        local.should_attach_ses_policy ? {
          SESEmailAccess = aws_iam_policy.ses_email_access.arn
        } : {}
      )

      # For future schedule https://registry.terraform.io/modules/terraform-aws-modules/eks/aws/latest/submodules/eks-managed-node-group#input_schedules
    }
    },
    terraform.workspace == local.etesting_cluster ? local.create_dedicated_node_group : {}
  )

  tags = merge(
    var.tags,
    {
      kubernetes_cluster = terraform.workspace
  })
}

# IAM policy allowing EKS nodes to pull from ECR pull-through cache for registry.k8s.io.
# Required for kubelet to auto-create repositories on first pull and to
# download cached images.
resource "aws_iam_policy" "ecr_pull_through_cache" {
  name        = join("-", [terraform.workspace, "ecr-pullthrough-k8s"])
  description = "Allow EKS nodes to pull from ECR pull-through cache for registry.k8s.io"
  policy      = data.aws_iam_policy_document.ecr_pull_through_cache.json

  tags = merge(
    {
      Name = "ecr-pullthrough-k8s"
    },
    var.tags
  )
}

data "aws_iam_policy_document" "ecr_pull_through_cache" {
  statement {
    sid    = "ECRPullThroughCacheAccess"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:CreateRepository",        # Auto-creates the repo on first pull of any image
      "ecr:BatchImportUpstreamImage" # Required to trigger pull-through fetch on cache miss;
                                     # without this ECR silently returns NotFound for uncached tags
    ]
    resources = ["arn:aws:ecr:*:${data.aws_caller_identity.current.account_id}:repository/ecr-pullthrough/k8s/*"]
  }
}

# AWS Auth ConfigMap management moved to separate module in v20.x
module "eks_aws_auth" {
  source  = "terraform-aws-modules/eks/aws//modules/aws-auth"
  version = "~> 20.0"

  manage_aws_auth_configmap = true

  aws_auth_users = local.admin_users_map

  depends_on = [
    module.eks_cluster,
  ]
}
