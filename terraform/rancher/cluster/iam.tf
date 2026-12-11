module "load_balancer_controller_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name                              = join("-", [terraform.workspace, "load-balancer-controller-role"])
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }

  tags = merge(
    {
      Name = "load-balancer-controller-role"
    },
    var.tags
  )
}

module "vpc_cni_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name             = join("-", [terraform.workspace, "vpc-cni-role"])
  attach_vpc_cni_policy = true
  vpc_cni_enable_ipv4   = true

  oidc_providers = {
    ex = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-node"]
    }
  }

  tags = merge(
    {
      Name = "vpc-cni-role"
    },
    var.tags
  )
}

resource "aws_iam_role_policy" "vpc_cni_describe_security_groups" {
  name = "vpc-cni-describe-security-groups"
  role = module.vpc_cni_irsa_role.iam_role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DescribeSecurityGroups"
        Effect   = "Allow"
        Action   = ["ec2:DescribeSecurityGroups"]
        Resource = "*"
      }
    ]
  })
}

module "ebs_csi_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name             = join("-", [terraform.workspace, "ebs-csi-role"])
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }

  tags = merge(
    {
      Name = "ebs-csi-role"
    },
    var.tags
  )
}

module "efs_csi_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name             = join("-", [terraform.workspace, "efs-csi-role"])
  attach_efs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:efs-csi-controller-sa"]
    }
  }

  tags = merge(
    {
      Name = "efs-csi-role"
    },
    var.tags
  )
}

module "external_dns_irsa_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name                     = join("-", [terraform.workspace, "external-dns-role"])
  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = ["arn:aws:route53:::hostedzone/*"]

  oidc_providers = {
    main = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:external-dns"]
    }
  }

  tags = merge(
    {
      Name = "external-dns-role"
    },
    var.tags
  )
}

module "cluster_autoscaler_role" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~>5.47.0"

  role_name                        = join("-", [terraform.workspace, "cluster-autoscaler"])
  attach_cluster_autoscaler_policy = true
  cluster_autoscaler_cluster_ids   = [module.eks_cluster.cluster_name]

  oidc_providers = {
    main = {
      provider_arn               = module.eks_cluster.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-cluster-autoscaler"]
    }
  }

  tags = merge(
    {
      Name = "cluster-autoscaler"
    },
    var.tags
  )
}

# S3 bucket access policy (customer managed)
resource "aws_iam_policy" "s3_bucket_access" {
  name        = join("-", [terraform.workspace, "s3-bucket-policy"])
  description = "S3 bucket access policy for folio buckets"
  policy      = data.aws_iam_policy_document.s3_bucket_policy.json

  tags = merge(
    {
      Name = "s3-bucket-policy"
    },
    var.tags
  )
}

# S3 bucket access policy document
data "aws_iam_policy_document" "s3_bucket_policy" {
  statement {
    sid    = "S3BucketListAccess"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:GetBucketVersioning"
    ]
    resources = [
      "arn:aws:s3:::folio-edev-*",
      "arn:aws:s3:::folio-etesting-*",
      "arn:aws:s3:::folio-tmp-*",
      "arn:aws:s3:::folio-eperf-*"
    ]
  }

  statement {
    sid    = "S3ObjectAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:GetObjectVersion",
      "s3:PutObjectVersionTagging"
    ]
    resources = [
      "arn:aws:s3:::folio-edev-*/*",
      "arn:aws:s3:::folio-etesting-*/*",
      "arn:aws:s3:::folio-tmp-*/*",
      "arn:aws:s3:::folio-eperf-*/*"
    ]
  }
}

# SES email policy for node group
resource "aws_iam_policy" "ses_email_access" {
  name        = join("-", [terraform.workspace, "ses-email-policy"])
  description = "SES email send policy for EKS nodes"
  policy      = data.aws_iam_policy_document.ses_email_policy.json

  tags = merge(
    {
      Name = "ses-email-policy"
    },
    var.tags
  )
}

data "aws_iam_policy_document" "ses_email_policy" {
  statement {
    sid    = "SESEmailAccess"
    effect = "Allow"
    actions = [
      "ses:SendEmail",
      "ses:SendRawEmail"
    ]
    resources = ["*"]
  }
}
