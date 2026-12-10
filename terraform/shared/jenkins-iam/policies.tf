data "aws_vpc" "this" {
  filter {
    name   = "tag:Name"
    values = [var.vpc_name]
  }
}

locals {
  account = data.aws_caller_identity.current.account_id
  region  = var.aws_region

  # Extra managed node groups that terraform/rancher/cluster creates for the etesting workspace.
  # The EKS module names their IAM role "<node group name>-eks-node-group-*" (no cluster prefix).
  dedicated_node_groups = ["cicypress", "cikarate", "cypress"]

  # Names of the IRSA roles from terraform/rancher/cluster/iam.tf, all "<cluster>-<suffix>".
  irsa_role_suffixes = [
    "load-balancer-controller-role",
    "vpc-cni-role",
    "ebs-csi-role",
    "efs-csi-role",
    "external-dns-role",
  ]

  # Roles the pipeline creates. "<cluster>-cluster-*" also covers the "<cluster>-cluster-autoscaler" IRSA role.
  role_arns = distinct(concat(
    [for c in var.cluster_names : "arn:aws:iam::${local.account}:role/${c}-cluster-*"],
    [for c in var.cluster_names : "arn:aws:iam::${local.account}:role/${c}-eks-node-group-*"],
    flatten([for c in var.cluster_names : [for s in local.irsa_role_suffixes : "arn:aws:iam::${local.account}:role/${c}-${s}"]]),
    [for g in local.dedicated_node_groups : "arn:aws:iam::${local.account}:role/${g}-eks-node-group-*"],
  ))

  # Customer managed policies the pipeline creates. Names are listed explicitly instead of "<cluster>-*" so that
  # unrelated policies sharing a prefix (for example rancher-folio-applications-registry-*) stay out of reach.
  #   <c>-cluster-*          EKS module cluster policy and <c>-cluster-ClusterEncryption<timestamp>
  #   <c>-ecr-pullthrough-k8s, <c>-s3-bucket-policy   from terraform/rancher/cluster/iam.tf and eks.tf
  #   AmazonEKS_*            IRSA module policies, named "AmazonEKS_*_Policy-<timestamp>" without a cluster prefix
  policy_arns = distinct(concat(
    flatten([for c in var.cluster_names : [
      "arn:aws:iam::${local.account}:policy/${c}-cluster-*",
      "arn:aws:iam::${local.account}:policy/${c}-ecr-pullthrough-k8s",
      "arn:aws:iam::${local.account}:policy/${c}-s3-bucket-policy",
    ]]),
    ["arn:aws:iam::${local.account}:policy/AmazonEKS_*"],
  ))

  # The only policies that may be attached to those roles. Blocks attaching AdministratorAccess and similar.
  attachable_policy_arns = concat(local.policy_arns, [
    "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy",
    "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController",
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMFullAccess",
  ])

  eks_prefix = "arn:aws:eks:${local.region}:${local.account}"
  ec2_prefix = "arn:aws:ec2:${local.region}:${local.account}"

  # One managed policy has a 6144 character limit and every role list below is repeated per cluster, so the
  # permissions are split by area. Seven policies stay within the limit of 10 managed policies per user and role.
  managed_policies = {
    state-and-read = data.aws_iam_policy_document.state_and_read.json
    eks-and-ec2    = data.aws_iam_policy_document.eks_and_ec2.json
    iam-roles      = data.aws_iam_policy_document.iam_roles.json
    iam-attach     = data.aws_iam_policy_document.iam_attach.json
    iam-pass       = data.aws_iam_policy_document.iam_pass.json
    iam-misc       = data.aws_iam_policy_document.iam_misc.json
    kms-and-extras = data.aws_iam_policy_document.kms_and_extras.json
    rds            = data.aws_iam_policy_document.rds.json
    msk            = data.aws_iam_policy_document.msk.json
    opensearch     = data.aws_iam_policy_document.opensearch.json
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# Terraform state, locking and read-only lookups
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "state_and_read" {
  statement {
    sid       = "StateBucketList"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.state_bucket}"]

    # `terraform workspace select/new` lists the workspace prefix.
    # The same condition decides whether S3 answers a missing key with 404 or 403. A fresh agent workspace has no
    # .terraform/environment, so `terraform init` first probes the DEFAULT workspace, whose state key is
    # var.state_default_workspace_key at the bucket root. That key does not exist; without it listed here S3 returns
    # 403 for it and init fails with "Error refreshing state: Unable to access object terraform.tfstate".
    # Listing it only turns that 403 into a 404 (empty state): it grants no read access to the object itself.
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = [var.state_key_prefix, "${var.state_key_prefix}/*", var.state_default_workspace_key, var.projects_key_prefix, "${var.projects_key_prefix}/*"]
    }
  }

  statement {
    sid       = "StateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${var.state_bucket}/${var.state_key_prefix}/*", "arn:aws:s3:::${var.state_bucket}/${var.projects_key_prefix}/*"]
  }

  statement {
    sid       = "StateLock"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:DeleteItem"]
    resources = ["arn:aws:dynamodb:${var.state_region}:${local.account}:table/${var.state_lock_table}"]
  }

  # Describe calls made by the aws provider, the EKS module, and by Rancher when it syncs the imported cluster
  # with the same keys (rancher2_cloud_credential).
  statement {
    sid = "ReadOnlyDescribe"
    actions = [
      "ec2:Describe*",
      "autoscaling:DescribeAutoScalingGroups",
      "eks:ListClusters",
      "eks:DescribeClusterVersions",
      "eks:DescribeAddonVersions",
      "eks:DescribeAddonConfiguration",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "ReadSSMParameters"
    actions   = ["ssm:GetParameter"]
    resources = [
      "arn:aws:ssm:${local.region}:${local.account}:parameter/docker_password",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/docker_username",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/folio-kafka",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/folio-opensearch",
    ]
  }

  statement {
    sid       = "S3CreateBucket"
    actions   = [
      "s3:AbortMultipartUpload",
      "s3:Create*",
      "s3:Delete*",
      "s3:Get*",
      "s3:List*",
      "s3:Put*"
    ]
    resources = ["arn:aws:s3:::folio-edev-*", "arn:aws:s3:::folio-etesting-*"]
  }

  statement {
    sid       = "WriteSSMParameters"
    actions   = ["ssm:PutParameter", "ssm:GetParameter", "ssm:DeleteParameter", "ssm:ListTagsForResource", "ssm:TagResource", "ssm:UntagResource"]
    resources = [
      "arn:aws:ssm:${local.region}:${local.account}:parameter/folio-edev-*",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/folio-etesting-*",
    ]
  }

  # Last-seen commit SHAs used by folioHashCommitCheck (folioQualityGates and other scheduled pipelines) to decide
  # whether anything changed since the previous run. The pipeline creates the parameters on first write, so
  # PutParameter is required. No delete/tag rights are needed.
  statement {
    sid     = "BuildShaTracking"
    actions = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [
      "arn:aws:ssm:${local.region}:${local.account}:parameter/platform-lsp",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/Hash-Commit",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/Hash-Commit-*",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/PLATFORM_LSP_SHA",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/FOLIO_INTEGRATION_TESTS_SHA",
      "arn:aws:ssm:${local.region}:${local.account}:parameter/STRIPES_TESTING_SHA",
    ]
  }

  statement {
    sid       = "DescribeSSMParameters"
    actions   = ["ssm:DescribeParameters"]
    resources = ["*"]
  }

  statement {
    sid       = "Route53HostedZone"
    actions   = ["route53:ListResourceRecordSets", "route53:ChangeResourceRecordSets", "route53:DeleteResourceRecordSets", "route53:GetChange"]
    resources = ["arn:aws:route53:::hostedzone/*", "arn:aws:route53:::change/*"]
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# EKS and EC2
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "eks_and_ec2" {
  # eks:CreateCluster is not authorised against a cluster ARN (the cluster does not exist yet), so it needs "*".
  # The cluster is always tagged kubernetes_cluster=<workspace> by terraform-aws-modules/eks (confirmed in CloudTrail),
  # so the request tag limits it to the clusters listed in var.cluster_names.
  statement {
    sid       = "EksCreateCluster"
    actions   = ["eks:CreateCluster", "eks:TagResource"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes_cluster"
      values   = var.cluster_names
    }
  }

  # CreateNodegroup, CreateAddon and CreateAccessEntry are authorised against the parent cluster ARN, not against the
  # nodegroup/addon/access-entry ARN that does not exist yet.
  statement {
    sid = "EksCluster"
    actions = [
      "eks:CreateNodegroup",
      "eks:CreateAddon",
      "eks:CreateAccessEntry",
      "eks:DeleteCluster",
      "eks:DescribeCluster",
      "eks:UpdateClusterConfig",
      "eks:UpdateClusterVersion",
      "eks:DescribeUpdate",
      "eks:ListUpdates",
      "eks:ListNodegroups",
      "eks:ListAddons",
      "eks:ListAccessEntries",
      "eks:TagResource",
      "eks:UntagResource",
    ]
    resources = [for c in var.cluster_names : "${local.eks_prefix}:cluster/${c}"]
  }

  statement {
    sid = "EksNodegroupAddonAccessEntry"
    actions = [
      "eks:CreateNodegroup",
      "eks:DeleteNodegroup",
      "eks:DescribeNodegroup",
      "eks:UpdateNodegroupConfig",
      "eks:UpdateNodegroupVersion",
      "eks:CreateAddon",
      "eks:DeleteAddon",
      "eks:DescribeAddon",
      "eks:UpdateAddon",
      "eks:CreateAccessEntry",
      "eks:DeleteAccessEntry",
      "eks:DescribeAccessEntry",
      "eks:UpdateAccessEntry",
      "eks:AssociateAccessPolicy",
      "eks:DisassociateAccessPolicy",
      "eks:ListAssociatedAccessPolicies",
      "eks:DescribeUpdate",
      "eks:TagResource",
      "eks:UntagResource",
    ]
    resources = flatten([for c in var.cluster_names : [
      "${local.eks_prefix}:nodegroup/${c}/*",
      "${local.eks_prefix}:addon/${c}/*",
      "${local.eks_prefix}:access-entry/${c}/*",
    ]])
  }

  statement {
    sid       = "SecurityGroupCreate"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["${local.ec2_prefix}:vpc/${data.aws_vpc.this.id}", "${local.ec2_prefix}:security-group/*"]
  }

  # Only groups created by this Terraform code (tag Terraform=true) can be changed or deleted
  statement {
    sid = "SecurityGroupModify"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
      "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
      "ec2:DeleteSecurityGroup",
    ]
    resources = ["${local.ec2_prefix}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:ResourceTag/Terraform"
      values   = ["true"]
    }
  }

  # Rule resources carry no tags of their own, so they cannot be covered by the tag condition above
  statement {
    sid = "SecurityGroupRules"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
    ]
    resources = ["${local.ec2_prefix}:security-group-rule/*"]
  }

  # Launch templates are created without tags by the EKS module, so they can only be scoped by region and account
  statement {
    sid = "LaunchTemplates"
    actions = [
      "ec2:CreateLaunchTemplate",
      "ec2:CreateLaunchTemplateVersion",
      "ec2:ModifyLaunchTemplate",
      "ec2:DeleteLaunchTemplate",
      "ec2:DeleteLaunchTemplateVersions",
    ]
    resources = ["${local.ec2_prefix}:launch-template/*"]
  }

  statement {
    sid       = "Tagging"
    actions   = ["ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["${local.ec2_prefix}:security-group/*", "${local.ec2_prefix}:security-group-rule/*", "${local.ec2_prefix}:launch-template/*"]
  }

  # eks:CreateNodegroup performs a dry-run RunInstances as the calling user (visible in CloudTrail as
  # RunInstances / Client.DryRunOperation, invokedBy "AWS Internal"). The dry run is still authorised against
  # the caller, so without this the node group creation fails with UnauthorizedOperation.
  statement {
    sid     = "NodegroupRunInstancesDryRun"
    actions = ["ec2:RunInstances"]
    resources = [
      "${local.ec2_prefix}:instance/*",
      "${local.ec2_prefix}:volume/*",
      "${local.ec2_prefix}:network-interface/*",
      "${local.ec2_prefix}:subnet/*",
      "${local.ec2_prefix}:security-group/*",
      "${local.ec2_prefix}:launch-template/*",
      "arn:aws:ec2:${local.region}::image/*",
      "arn:aws:ec2:${local.region}::snapshot/*",
    ]
  }

  statement {
    sid       = "NodegroupRunInstancesTags"
    actions   = ["ec2:CreateTags"]
    resources = ["${local.ec2_prefix}:instance/*", "${local.ec2_prefix}:volume/*", "${local.ec2_prefix}:network-interface/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances"]
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# IAM: roles, policies and the OIDC provider created by the EKS and IRSA modules
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "iam_roles" {
  statement {
    sid = "ManageClusterRoles"
    actions = [
      "iam:CreateRole",
      "iam:GetRole",
      "iam:DeleteRole",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = local.role_arns
  }

}

data "aws_iam_policy_document" "iam_attach" {
  # Attaching is limited to the policies listed in locals.attachable_policy_arns
  statement {
    sid       = "AttachApprovedPolicies"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = local.role_arns

    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values   = local.attachable_policy_arns
    }
  }

}

data "aws_iam_policy_document" "iam_pass" {
  # Creating a cluster passes the roles to EKS, and add-ons with service_account_role_arn (vpc-cni, ebs/efs csi)
  # pass the IRSA roles
  statement {
    sid       = "PassClusterRoles"
    actions   = ["iam:PassRole"]
    resources = local.role_arns
  }
}

data "aws_iam_policy_document" "iam_misc" {
  statement {
    sid = "ManageClusterPolicies"
    actions = [
      "iam:CreatePolicy",
      "iam:GetPolicy",
      "iam:DeletePolicy",
      "iam:TagPolicy",
      "iam:UntagPolicy",
      "iam:ListPolicyVersions",
      "iam:GetPolicyVersion",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion",
      "iam:ListEntitiesForPolicy",
    ]
    resources = local.policy_arns
  }

  statement {
    sid = "ManageOidcProvider"
    actions = [
      "iam:CreateOpenIDConnectProvider",
      "iam:GetOpenIDConnectProvider",
      "iam:DeleteOpenIDConnectProvider",
      "iam:TagOpenIDConnectProvider",
      "iam:UntagOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:AddClientIDToOpenIDConnectProvider",
      "iam:RemoveClientIDFromOpenIDConnectProvider",
    ]
    resources = ["arn:aws:iam::${local.account}:oidc-provider/oidc.eks.${local.region}.amazonaws.com/id/*"]
  }

  # EKS validates that its service-linked roles exist using the CALLER's credentials before creating a cluster or node
  # group. Without iam:GetRole on them CreateNodegroup fails with "Failed to validate if SLR:
  # AWSServiceRoleForAmazonEKSNodegroup already exists due to missing permissions for 'iam:GetRole'".
  statement {
    sid     = "EksServiceLinkedRoleLookup"
    actions = ["iam:GetRole"]
    resources = [
      "arn:aws:iam::${local.account}:role/aws-service-role/eks.amazonaws.com/AWSServiceRoleForAmazonEKS",
      "arn:aws:iam::${local.account}:role/aws-service-role/eks-nodegroup.amazonaws.com/AWSServiceRoleForAmazonEKSNodegroup",
      "arn:aws:iam::${local.account}:role/aws-service-role/autoscaling.amazonaws.com/AWSServiceRoleForAutoScaling",
    ]
  }

  statement {
    sid       = "EksServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["eks.amazonaws.com", "eks-nodegroup.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# KMS secrets encryption key (EKS module default) and optional Cognito for Kibana
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "kms_and_extras" {
  statement {
    sid       = "KmsCreateKey"
    actions   = ["kms:CreateKey", "kms:ListAliases"]
    resources = ["*"]
  }

  # The key policy written by the module makes the caller a key administrator, so no extra key policy edits are
  # needed. TagResource cannot be limited by resource tag because the tags are applied while the key is created.
  statement {
    sid = "KmsKeyRead"
    actions = [
      "kms:DescribeKey",
      "kms:GetKeyPolicy",
      "kms:GetKeyRotationStatus",
      "kms:ListResourceTags",
      "kms:TagResource",
      "kms:UntagResource",
    ]
    resources = ["arn:aws:kms:${local.region}:${local.account}:key/*"]
  }

  # Mutating or destructive key actions only on keys the EKS module created (tag terraform-aws-modules=eks)
  statement {
    sid = "KmsKeyManageModuleKeys"
    actions = [
      "kms:EnableKeyRotation",
      "kms:DisableKeyRotation",
      "kms:PutKeyPolicy",
      "kms:UpdateKeyDescription",
      "kms:ScheduleKeyDeletion",
      "kms:CancelKeyDeletion",
      "kms:CreateAlias",
      "kms:DeleteAlias",
      "kms:UpdateAlias",
    ]
    resources = ["arn:aws:kms:${local.region}:${local.account}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/terraform-aws-modules"
      values   = ["eks"]
    }
  }

  statement {
    sid       = "KmsAliases"
    actions   = ["kms:CreateAlias", "kms:DeleteAlias", "kms:UpdateAlias"]
    resources = [for c in var.cluster_names : "arn:aws:kms:${local.region}:${local.account}:alias/eks/${c}"]
  }

  # EKS creates the secrets-encryption grant using the caller's credentials (CloudTrail: CreateGrant, "AWS Internal")
  statement {
    sid       = "KmsGrantsForEks"
    actions   = ["kms:CreateGrant", "kms:ListGrants", "kms:RevokeGrant", "kms:RetireGrant"]
    resources = ["arn:aws:kms:${local.region}:${local.account}:key/*"]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  # Only used when the pipeline runs with ENABLE_LOGGING=true (logging.tf creates a Kibana Cognito user pool)
  # CreateUserPool (the pool does not exist yet) and DescribeUserPoolDomain have no resource type, so they need "*"
  dynamic "statement" {
    for_each = var.enable_logging_permissions ? [1] : []

    content {
      sid       = "CognitoNoResourceType"
      actions   = ["cognito-idp:CreateUserPool", "cognito-idp:DescribeUserPoolDomain"]
      resources = ["*"]
    }
  }

  dynamic "statement" {
    for_each = var.enable_logging_permissions ? [1] : []

    content {
      sid = "CognitoForKibana"
      actions = [
        "cognito-idp:DescribeUserPool",
        "cognito-idp:UpdateUserPool",
        "cognito-idp:DeleteUserPool",
        "cognito-idp:CreateUserPoolClient",
        "cognito-idp:DescribeUserPoolClient",
        "cognito-idp:UpdateUserPoolClient",
        "cognito-idp:DeleteUserPoolClient",
        "cognito-idp:CreateUserPoolDomain",
        "cognito-idp:DeleteUserPoolDomain",
        "cognito-idp:GetUserPoolMfaConfig",
        "cognito-idp:ListTagsForResource",
        "cognito-idp:TagResource",
        "cognito-idp:UntagResource",
      ]
      resources = ["arn:aws:cognito-idp:${local.region}:${local.account}:userpool/*"]
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# RDS database management (parameter groups, clusters, instances)
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "rds" {
  statement {
    sid = "RdsParameterGroups"
    actions = [
      "rds:CreateDBParameterGroup",
      "rds:DescribeDBParameterGroups",
      "rds:DescribeDBParameters",
      "rds:DeleteDBParameterGroup",
      "rds:ModifyDBParameterGroup",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
      "rds:ListTagsForResource",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:pg:*"]
  }

  statement {
    sid = "RdsClusterParameterGroups"
    actions = [
      "rds:CreateDBClusterParameterGroup",
      "rds:DescribeDBClusterParameterGroups",
      "rds:DescribeDBClusterParameters",
      "rds:DeleteDBClusterParameterGroup",
      "rds:ModifyDBClusterParameterGroup",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
      "rds:ListTagsForResource",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:cluster-pg:*"]
  }

  # RestoreDBClusterFromSnapshot is authorised against every resource it references: the target cluster, the SOURCE
  # snapshot, the cluster parameter group and the subnet group. Missing any one fails with AccessDenied on it.
  statement {
    sid     = "RdsRestoreFromSnapshot"
    actions = ["rds:RestoreDBClusterFromSnapshot"]
    resources = [
      "arn:aws:rds:${local.region}:${local.account}:cluster:*",
      "arn:aws:rds:${local.region}:${local.account}:cluster-snapshot:*",
      "arn:aws:rds:${local.region}:${local.account}:cluster-pg:*",
      "arn:aws:rds:${local.region}:${local.account}:subgrp:*",
    ]
  }

  # CreateDBCluster / ModifyDBCluster are authorised against the cluster AND the parameter group and subnet group
  # they reference, so those ARNs are listed here too.
  statement {
    sid = "RdsClusters"
    actions = [
      "rds:CreateDBCluster",
      "rds:DescribeDBClusters",
      "rds:DeleteDBCluster",
      "rds:ModifyDBCluster",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
      "rds:ListTagsForResource",
      "rds:RemoveFromGlobalCluster",
    ]
    resources = [
      "arn:aws:rds:${local.region}:${local.account}:cluster:*",
      "arn:aws:rds:${local.region}:${local.account}:cluster-pg:*",
      "arn:aws:rds:${local.region}:${local.account}:subgrp:*",
    ]
  }

  statement {
    sid = "RdsClusterSnapshots"
    actions = [
      "rds:DescribeDBClusterSnapshots",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:cluster-snapshot:*"]
  }

  # A cluster instance (aws_rds_cluster_instance) is created with CreateDBInstance, which is authorised against the
  # instance AND the cluster, parameter group and subnet group it joins.
  statement {
    sid = "RdsInstances"
    actions = [
      "rds:CreateDBInstance",
      "rds:DescribeDBInstances",
      "rds:DeleteDBInstance",
      "rds:ModifyDBInstance",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
      "rds:ListTagsForResource",
    ]
    resources = [
      "arn:aws:rds:${local.region}:${local.account}:db:*",
      "arn:aws:rds:${local.region}:${local.account}:cluster:*",
      "arn:aws:rds:${local.region}:${local.account}:pg:*",
      "arn:aws:rds:${local.region}:${local.account}:subgrp:*",
    ]
  }

  statement {
    sid = "RdsInstanceSnapshots"
    actions = [
      "rds:DescribeDBSnapshots",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:snapshot:*"]
  }

  statement {
    sid = "RdsSubnetGroups"
    actions = [
      "rds:CreateDBSubnetGroup",
      "rds:DescribeDBSubnetGroups",
      "rds:DeleteDBSubnetGroup",
      "rds:ModifyDBSubnetGroup",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:subgrp:*"]
  }

  statement {
    sid = "RdsSecurityGroups"
    actions = [
      "rds:CreateDBSecurityGroup",
      "rds:DescribeDBSecurityGroups",
      "rds:DeleteDBSecurityGroup",
      "rds:ModifyDBSecurityGroup",
      "rds:AuthorizeDBSecurityGroupIngress",
      "rds:RevokeDBSecurityGroupIngress",
    ]
    resources = ["arn:aws:rds:${local.region}:${local.account}:secgrp:*"]
  }

  # storage_encrypted = true uses the AWS-managed aws/rds key. RDS creates a grant on that key using the caller's
  # credentials during the restore (CloudTrail shows CreateGrant by the user), so the caller needs CreateGrant and
  # DescribeKey. The data-key and decrypt operations are done by RDS through that grant, not by this identity.
  # The resource stays key/* because the managed key id is not known in advance; kms:ViaService limits these to
  # calls RDS makes on the caller's behalf, not direct key use.
  statement {
    sid = "RdsKmsForEncryptedStorage"
    actions = [
      "kms:CreateGrant",
      "kms:DescribeKey",
    ]
    resources = ["arn:aws:kms:${local.region}:${local.account}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["rds.${local.region}.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# MSK (Managed Streaming for Kafka) management
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "msk" {
  statement {
    sid = "MskClusterManagement"
    actions = [
      "kafka:CreateCluster",
      "kafka:DescribeCluster",
      "kafka:DescribeClusters",
      "kafka:DeleteCluster",
      "kafka:UpdateClusterConfiguration",
      "kafka:ListClusters",
      "kafka:TagResource",
      "kafka:UntagResource",
      "kafka:ListTagsForResource",
    ]
    resources = ["arn:aws:kafka:${local.region}:${local.account}:cluster/*"]
  }

  statement {
    sid = "MskConfigurationManagement"
    actions = [
      "kafka:CreateConfiguration",
      "kafka:DescribeConfiguration",
      "kafka:DescribeConfigurations",
      "kafka:DeleteConfiguration",
      "kafka:ListConfigurations",
      "kafka:TagResource",
      "kafka:UntagResource",
      "kafka:ListTagsForResource",
    ]
    resources = ["arn:aws:kafka:${local.region}:${local.account}:configuration/*"]
  }

  statement {
    sid = "MskListOperations"
    actions = [
      "kafka:ListBootstrapBrokers",
      "kafka:ListKafkaVersions",
    ]
    resources = ["*"]
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# OpenSearch domain management
# ---------------------------------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "opensearch" {
  statement {
    sid = "OpenSearchDomainManagement"
    actions = [
      "es:CreateElasticsearchDomain",
      "es:DescribeElasticsearchDomain",
      "es:DescribeElasticsearchDomains",
      "es:DeleteElasticsearchDomain",
      "es:UpdateElasticsearchDomainConfig",
      "es:ListDomainNames",
      "es:ListElasticsearchVersions",
      "es:AddTags",
      "es:RemoveTags",
      "es:ListTags",
    ]
    resources = ["arn:aws:es:${local.region}:${local.account}:domain/*"]
  }

  statement {
    sid = "OpenSearchDescribeOperations"
    actions = [
      "es:DescribeReservedElasticsearchInstances",
      "es:DescribeReservedElasticsearchInstanceOfferings",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "this" {
  for_each = local.managed_policies

  name        = "${var.role_name}-${each.key}"
  description = "createAwsEksCluster pipeline permissions: ${each.key}"
  policy      = each.value

  tags = merge(var.tags, { Name = "${var.role_name}-${each.key}" })
}
