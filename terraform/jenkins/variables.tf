variable "region" {
  type        = string
  default     = "us-west-2"
  description = "AWS region for resources provision"
}

variable "prefix" {
  type        = string
  description = "A name prefix to use for all resources."
  default     = "folio"
}

variable "vpc_cidr" {
  type        = string
  default     = "192.168.0.0/16"
  description = "CIDR block for the new VPC."
}

variable "ami_id" {
  type        = string
  description = "Amazon Linux 2023 x86_64 AMI ID (aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64)."
  default     = "ami-0fd83bac0b1385118"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type for Jenkins."
  default     = "m7a.xlarge"
}

variable "volume_size" {
  type        = number
  description = "Size of the Jenkins EBS volume in GB."
  default     = 500
}

variable "volume_type" {
  type        = string
  description = "Type of the EBS volume."
  default     = "gp3"
}

variable "enable_restore" {
  type        = bool
  description = "Whether to restore from a given EBS snapshot."
  default     = false
}

variable "restore_snapshot_id" {
  type        = string
  description = "The snapshot ID to restore if enable_restore = true."
  default     = ""
}

variable "jenkins_version" {
  type        = string
  description = "The version of Jenkins to install."
  default     = "2.580.3"
}

variable "route53_zone_id" {
  type        = string
  description = "Route53 Hosted Zone ID where DNS record will be created."
  default     = "Z3T7T50VQ846GQ"
}

variable "route53_record_name" {
  type        = string
  description = "DNS record name to point to the ALB."
  default     = "jenkins.ci.folio.org"
}

variable "certificate_arn" {
  type        = string
  description = "ARN of the ACM certificate for the ALB."
  default     = "arn:aws:acm:us-west-2:732722833398:certificate/b1e1ca4b-0f0a-41c8-baaa-8b64a1cd4e0a"
}

variable "github_hook_cidrs" {
  type        = list(string)
  description = "IPv4 'hooks' ranges from https://api.github.com/meta allowed to call /github-webhook/."
  default = [
    "9.234.106.48/28",
    "9.234.98.160/28",
    "9.234.98.176/28",
    "192.30.252.0/22",
    "185.199.108.0/22",
    "140.82.112.0/20",
    "143.55.64.0/20"
  ]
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
