variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "Region where the EKS clusters are provisioned"
}

variable "user_name" {
  type        = string
  default     = "jenkins-service-user"
  description = "IAM user whose static keys are stored in Jenkins as 'aws-jenkins-service-user'. Programmatic access only"
}

variable "role_name" {
  type        = string
  default     = "jenkins-eks-provisioner-role"
  description = "IAM role holding the permissions required by the createAwsEksCluster pipeline"
}

variable "attach_policies_to_user" {
  type        = bool
  default     = true
  description = <<-EOT
    Attach the permission policies directly to the user as well as to the role.
    The pipeline passes the user's static keys straight to Terraform and stores them in a Rancher cloud
    credential, so neither path assumes the role. Set to false only after the pipeline assumes the role.
  EOT
}

variable "cluster_names" {
  type        = list(string)
  default     = ["folio-edev", "folio-etesting", "rancher", "folio-jenkins-agents"]
  description = <<-EOT
    EKS cluster names (== Terraform workspace names of terraform/rancher/cluster) the role may manage.
    The EKS and IRSA modules name every IAM role and policy "<cluster>-...", so IAM, EKS and KMS permissions are
    scoped by this list. A cluster that is not listed here cannot be created or changed by the pipeline.
    Caveat: policy ARNs are matched as "<cluster>-*", so "rancher" also matches existing "rancher-*" policies that
    belong to other stacks (for example rancher-folio-applications-registry-*).
  EOT
}

variable "vpc_name" {
  type        = string
  default     = "folio-rancher-vpc"
  description = "Name tag of the VPC the clusters are built in. Security group creation is limited to this VPC"
}

variable "enable_logging_permissions" {
  type        = bool
  default     = true
  description = "Grant Cognito permissions needed when the pipeline runs with ENABLE_LOGGING=true (Kibana user pool)"
}

variable "state_bucket" {
  type        = string
  default     = "folio-terraform"
  description = "S3 bucket holding Terraform state"
}

variable "state_region" {
  type        = string
  default     = "us-east-1"
  description = "Region of the state bucket and lock table"
}

variable "state_key_prefix" {
  type        = string
  default     = "folio-rancher/clusters"
  description = "workspace_key_prefix of terraform/rancher/cluster backend"
}

variable "projects_key_prefix" {
  type        = string
  default     = "folio-rancher/projects"
  description = "workspace_key_prefix of terraform/rancher/projects backend"
}

variable "state_default_workspace_key" {
  type        = string
  default     = "terraform.tfstate"
  description = "State key of the backend's default workspace (the backend's `key`, at the bucket root). It is probed by `terraform init` before a workspace is selected"
}

variable "state_lock_table" {
  type        = string
  default     = "folio-terraform-lock"
  description = "DynamoDB table used for state locking"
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
