variable "cluster_name" {
  description = "Name of the Rancher/EKS cluster where the resources will be provisioned."
  type        = string
}

variable "namespace_name" {
  description = "Kubernetes namespace in which to deploy PostgreSQL and its PVC."
  type        = string
}

variable "service_name" {
  description = "Name of the PostgreSQL StatefulSet and Service; mgr-applications connects to this host."
  type        = string
  default     = "postgres-postgresql"
}

variable "image_registry" {
  description = "Registry of the official PostgreSQL image."
  type        = string
  default     = "docker.io"
}

variable "image_repository" {
  description = "Repository of the official PostgreSQL image."
  type        = string
  default     = "library/postgres"
}

variable "image_tag" {
  description = "Tag of the PostgreSQL image."
  type        = string
  default     = "16.16-bookworm"
}

variable "image_digest" {
  description = "Digest of the PostgreSQL image; when set, the image is pulled by digest. Empty to pull by tag."
  type        = string
  default     = "sha256:cd0e9518bda5f2ea667ff84d22795d089720c883f288e215d97ce57437e8ef37"
}

variable "memory_request" {
  description = "Memory request of the PostgreSQL container."
  type        = string
  default     = "2Gi"
}

variable "memory_limit" {
  description = "Memory limit of the PostgreSQL container."
  type        = string
  default     = "4Gi"
}

variable "postgres_parameters" {
  description = "PostgreSQL server parameters passed as -c name=value; they override the built-in ones."
  type        = map(string)
  default     = {}
}

variable "db_username" {
  description = "Application database role, created on the first start of an empty volume."
  type        = string
  default     = "far_admin"
}

variable "db_name" {
  description = "Name of the application database to be created."
  type        = string
  default     = "far_db"
}

variable "db_port" {
  description = "Port on which PostgreSQL will listen."
  type        = number
  default     = 5432
}

variable "db_charset" {
  description = "PostgreSQL database charset"
  type        = string
  default     = "UTF-8"
}

variable "db_max_pool_size" {
  description = "Maximum size of the database connection pool of mgr-applications (DB_MAXPOOLSIZE)."
  type        = string
  default     = "50"
}

variable "db_max_connections" {
  description = "PostgreSQL max_connections. Keep it above DB_MAXPOOLSIZE multiplied by the maximum number of mgr-applications replicas."
  type        = number
  default     = 500
}

variable "db_query_timeout" {
  description = "PostgreSQL query timeout in milliseconds"
  type        = string
  default     = "60000"
}

variable "password_length" {
  description = "Length of the generated PostgreSQL passwords."
  type        = number
  default     = 32
}

variable "password_override_special" {
  description = "Custom set of special characters to use when generating passwords."
  type        = string
  default     = "!#%^*()-_=+[]{}<>?"
}

variable "credentials_store" {
  description = "AWS service that keeps the database credentials: \"secretsmanager\" (Secrets Manager secret) or \"ssm\" (SSM Parameter Store SecureString)."
  type        = string
  default     = "secretsmanager"

  validation {
    condition     = contains(["secretsmanager", "ssm"], var.credentials_store)
    error_message = "credentials_store must be either \"secretsmanager\" or \"ssm\"."
  }
}

variable "db_password_override" {
  description = "Password of the application database user to write instead of a generated one."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "db_superuser_password_override" {
  description = "Password of the postgres superuser to write instead of a generated one."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "ebs_encrypted" {
  description = "Encrypt the EBS volume; encryption cannot be changed in place."
  type        = bool
  default     = true
}

variable "ebs_size" {
  description = "Size of the EBS volume in GiB."
  type        = number
  default     = 100
}

variable "ebs_type" {
  description = "Type of EBS volume (e.g. gp3, io2)."
  type        = string
  default     = "gp3"
}

variable "ebs_iops" {
  description = "Provisioned IOPS for the EBS volume when using io1/io2/gp3 types."
  type        = number
  default     = 3000
}

variable "ebs_throughput" {
  description = "Throughput in MB/s for gp3 volumes."
  type        = number
  default     = 125
}

variable "filesystem_type" {
  description = "Filesystem type to format the EBS volume (e.g. ext4, xfs)."
  type        = string
  default     = "ext4"
}

variable "tags" {
  description = "Tags to apply to all AWS resources."
  type        = map(string)
  default     = {}
}

variable "snapshot_id" {
  description = "The ID of the EBS snapshot to restore from. If not provided, a new volume will be created."
  type        = string
  default     = null
}

variable "enable_backups" {
  description = "Enable automated EBS volume backups using AWS Data Lifecycle Manager"
  type        = bool
  default     = true
}

variable "dlm_execution_role_arn" {
  description = "ARN of an existing IAM role for the DLM lifecycle policy. If provided, the DLM role and its policies are not created; the role must grant the snapshot permissions itself."
  type        = string
  default     = null
}
