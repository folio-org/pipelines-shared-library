variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "Rancher AWS region for S3 buckets"
}

variable "aws_access_key_id" {
  type        = string
  description = "AWS Access Key ID"
}

variable "aws_secret_access_key" {
  type        = string
  description = "AWS Secret Access Key"
}

variable "admin_users" {
  type        = string
  default     = ""
  description = "Comma separated list of admin users"
}

variable "register_in_rancher" {
  type        = bool
  default     = false
  description = "True if eks cluster should be registered in Rancher"
}

variable "rancher_server_url" {
  type        = string
  default     = "https://rancher.ci.folio.org/v3"
  description = "Rancher server URL"
}

variable "rancher_token_key" {
  type        = string
  default     = ""
  description = "Rancher token key"
}

variable "root_domain" {
  type    = string
  default = "ci.folio.org"
}

variable "vpc_name" {
  type        = string
  default     = "folio-rancher-vpc"
  description = "VPC name"
}

variable "eks_nodes_type" {
  type        = string
  default     = "ON_DEMAND"
  description = "Type of capacity associated with the EKS Node Group. Valid values: ON_DEMAND, SPOT(for testing purposes only)"
}

variable "eks_nodes_group_size" {
  type = object({
    min_size : number,
    max_size : number,
    desired_size : number,
  })
  default     = { "min_size" : 2, "max_size" : 4, "desired_size" : 2 }
  description = "Minimum and maximum number of instances/nodes"
}

variable "asg_instance_types" {
  type        = list(string)
  default     = ["r6a.xlarge"]
  description = "List of EC2 instance machine types to be used in EKS."
}

variable "cluster_endpoint_private_access" {
  type        = bool
  default     = true
  description = "Indicates whether or not the Amazon EKS private API server endpoint is enabled"
}

variable "cluster_endpoint_public_access" {
  type        = bool
  default     = true
  description = "Indicates whether or not the Amazon EKS public API server endpoint is enabled"
}

variable "cluster_endpoint_public_access_cidrs" {
  type = list(string)
  default = [
    "86.57.255.94/32",
    "213.184.231.20/32",
    "202.65.196.242/32",
    "195.56.119.209/32",
    "195.56.119.212/32",
    "35.246.145.25/32",
    "34.107.24.100/32",
    "203.170.48.2/32",
    "4.151.188.146/32",
    "85.223.209.18/32",
    "34.181.135.170/32",
    "34.48.191.174/32",

    # AWS us-west-2 egress IPs (account 732722833398), snapshot of 2026-12-03.
    # NAT gateways: source IP of Jenkins / Rancher traffic leaving their VPCs.
    "52.26.140.75/32",  # nat-098e226c55550d15e, folio-jenkins-vpc (folio-jenkins-nat-eip)
    "44.226.255.65/32", # nat-09e2da3d4e6be9cd0, folio-rancher-vpc (folio-rancher-vpc-nat-eip)
    # Internet gateway side: public IPs on the ELB ENIs of folio-jenkins-alb (folio-jenkins-vpc, igw-0d245c4ee0149ecd7).
    "32.189.67.97/32",  # eni-0d977ca75e39f502d
    "54.188.58.140/32", # eni-030049dd87d325623
  ]
  description = "List of CIDR blocks which can access the Amazon EKS public API server endpoint. Only applies when cluster_endpoint_public_access is true."

  validation {
    condition     = alltrue([for c in var.cluster_endpoint_public_access_cidrs : can(cidrhost(c, 0))])
    error_message = "Every entry in cluster_endpoint_public_access_cidrs must be a valid CIDR block (e.g. 203.0.113.10/32)."
  }
}

variable "cluster_api_ingress_cidrs" {
  type = list(string)
  default = [
    "10.0.0.0/16",    # folio-rancher-vpc (Rancher server, EKS clusters)
    "192.168.0.0/16", # folio-jenkins-vpc, peered via pcx-0d23bd1c5e4d379fc
  ]
  description = "Private CIDR blocks allowed to reach the EKS private API endpoint on 443 (cluster security group). Public IPs belong in cluster_endpoint_public_access_cidrs instead."

  validation {
    condition     = alltrue([for c in var.cluster_api_ingress_cidrs : can(cidrhost(c, 0))])
    error_message = "Every entry in cluster_api_ingress_cidrs must be a valid CIDR block (e.g. 10.0.0.0/16)."
  }
}

variable "tags" {
  type = map(any)
  default = {
    Terraform = "true"
    Project   = "folio"
    Team      = "kitfox"
  }
  description = "Default tags"
}

variable "index_policy_name" {
  type        = string
  default     = "logstash_policy"
  description = "A policy name cannot start with an underscore and cannot contain a comma or a space."
}

variable "index_template_name" {
  type        = string
  default     = "logstash_template"
  description = "A unique identifier for this template."
}

variable "grafana_admin_password" {
  type        = string
  default     = "SuperSecret"
  description = "GitHub OAuth client ID"
}

variable "github_client_id" {
  type        = string
  default     = ""
  description = "Password for Grafana admin user"
}

variable "github_client_secret" {
  type        = string
  default     = ""
  description = "GitHub OAuth client Secret"
}

# variable "kubecost_licence_key" {
#   type        = string
#   description = "Apply business or enterprise product license key"
# }

# variable "deploy_kubecost" {
#   type        = bool
#   default     = false
#   description = "Deploy Kubecost tool if true"
# }

# variable "deploy_sorry_cypress" {
#   type        = bool
#   default     = false
#   description = "Deploy Sorry Cypress tool if true"
# }

variable "enable_logging" {
  type        = bool
  default     = false
  description = "Deploy ELK stack if true"
}

variable "enable_monitoring" {
  type        = bool
  default     = false
  description = "Deploy Prometheus monitor if true"
}

# variable "slack_webhook_url" {
#   type        = string
#   description = "Apply slack api url for slack webhook"
# }
