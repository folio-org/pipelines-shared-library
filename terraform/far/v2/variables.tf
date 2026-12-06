variable "aws_region" {
  description = "AWS region where resources will be created"
  type        = string
  default     = "us-west-2"
}

variable "rancher_server_url" {
  description = "Rancher server URL"
  type        = string
  default     = "https://rancher.ci.folio.org/v3"
}

variable "rancher_token_key" {
  description = "Rancher API token key for authentication"
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "cluster_name" {
  description = "Name of the Rancher cluster where resources will be deployed"
  default     = "rancher"
  type        = string
}

variable "rancher_cluster_id" {
  description = "Rancher cluster ID. If not provided, it is \"local\" for the \"rancher\" cluster and is looked up by cluster_name otherwise."
  type        = string
  default     = null
}

variable "project_name" {
  description = "Name of the Rancher project/namespace"
  default     = "folio-applications-registry"
  type        = string
}

variable "domain_name" {
  description = "Domain name for the applications"
  type        = string
  default     = "far.ci.folio.org"
}

variable "volume_size" {
  description = "Size of the EBS volume in GiB"
  type        = number
  default     = 100
}

variable "volume_type" {
  description = "Type of the EBS volume"
  type        = string
  default     = "gp3"
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default = {
    Terraform   = "true"
    Environment = "production"
    Project     = "folio"
    Team        = "kitfox"
  }
}

variable "postgres_chart_repository" {
  description = "Helm repository of the PostgreSQL (Bitnami) chart"
  type        = string
  default     = "https://repository.folio.org/repository/folio-helm-infrastructure"
}

variable "postgres_chart_version" {
  description = "Version of the PostgreSQL Helm chart"
  type        = string
  default     = "16.7.27"
}

variable "postgres_image_registry" {
  description = "Registry of the PostgreSQL image"
  type        = string
  default     = "docker.io"
}

variable "postgres_image_repository" {
  description = "Repository of the PostgreSQL image"
  type        = string
  default     = "bitnamilegacy/postgresql"
}

variable "postgres_image_tag" {
  description = "Tag of the PostgreSQL image"
  type        = string
  default     = "16.4.0"
}

variable "postgres_image_digest" {
  description = "Optional digest of the PostgreSQL image; when set, the image is pulled by digest"
  type        = string
  default     = ""
}

variable "ebs_encrypted" {
  description = "Encrypt the EBS volume. Keep false to adopt an unencrypted volume, e.g. one migrated from v1; encryption cannot be changed in place"
  type        = bool
  default     = true
}

variable "enable_waf" {
  description = "Create a WAF web ACL with the write header check and attach it to the ALB. Without it, restrict access to the ALB by other means, e.g. the inbound-cidrs ingress annotation"
  type        = bool
  default     = true
}

variable "postgres_extra_helm_values" {
  description = "Additional YAML values for the PostgreSQL Helm release (e.g. image registry overrides), applied after the built-in values. Helm deep-merges maps and replaces lists"
  type        = string
  default     = ""
}

variable "mgr_chart_version" {
  description = "Version of the mgr-applications Helm chart; null installs the latest version from the repository"
  type        = string
  default     = null
}

variable "snapshot_id" {
  description = "The ID of the EBS snapshot to restore from. If not provided, a new volume will be created."
  type        = string
  default     = null
}

variable "mgr_app_image_repository" {
  description = "Docker repository for the mgr-applications image"
  type        = string
  default     = "folioorg/mgr-applications"
}

variable "mgr_app_image_tag" {
  description = "Docker tag for the mgr-applications image. It must not be older than the version that migrated the database"
  type        = string
  default     = "4.0.5"
}

variable "mgr_app_image_digest" {
  description = "Optional digest of the mgr-applications image; when set, the image is pulled by digest"
  type        = string
  default     = ""
}

variable "credentials_store" {
  description = "AWS service that keeps the database credentials: \"secretsmanager\" (Secrets Manager secret) or \"ssm\" (SSM Parameter Store SecureString)"
  type        = string
  default     = "secretsmanager"

  validation {
    condition     = contains(["secretsmanager", "ssm"], var.credentials_store)
    error_message = "credentials_store must be either \"secretsmanager\" or \"ssm\"."
  }
}

variable "db_password_override" {
  description = "Password of the application database user to write instead of a generated one, e.g. the current password of a database restored from a snapshot"
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "db_superuser_password_override" {
  description = "Password of the postgres superuser to write instead of a generated one, e.g. the current password of a database restored from a snapshot"
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "enable_backups" {
  description = "Enable automated EBS volume backups using AWS Data Lifecycle Manager"
  type        = bool
  default     = true
}

variable "dlm_execution_role_arn" {
  description = "ARN of an existing IAM role for the DLM lifecycle policy. If provided, the DLM role and its policies are not created"
  type        = string
  default     = null
}

variable "mgr_app_memory_limit" {
  description = "Memory limit for the mgr-applications pod"
  type        = string
  default     = "2048Mi"
}

variable "mgr_app_memory_request" {
  description = "Memory request for the mgr-applications pod"
  type        = string
  default     = "1536Mi"
}

variable "mgr_app_autoscaling_enabled" {
  description = "Enable horizontal pod autoscaling for mgr-applications"
  type        = bool
  default     = true
}

variable "mgr_app_autoscaling_min_replicas" {
  description = "Minimum number of pod replicas for mgr-applications autoscaling"
  type        = number
  default     = 1
}

variable "mgr_app_autoscaling_max_replicas" {
  description = "Maximum number of pod replicas for mgr-applications autoscaling"
  type        = number
  default     = 5
}

variable "mgr_app_autoscaling_target_memory_utilization" {
  description = "Target memory utilization percentage for mgr-applications autoscaling"
  type        = number
  default     = 50
}

variable "mgr_app_extra_java_opts" {
  description = "List of additional Java options for the mgr-applications"
  type        = list(string)
  default = [
    "-Dlogging.level.root=INFO -Dsecure_store=AwsSsm -Dsecure_store_props=/usr/ms/aws_ss.properties",
    "-XX:MaxRAMPercentage=70.0"
  ]
}

variable "ingress_group_name" {
  description = "ALB ingress group of FAR. A dedicated group gives FAR its own ALB, TLS policy and WAF"
  type        = string
  default     = "far"
}

variable "ssl_policy" {
  description = "TLS security policy of the ALB HTTPS listener"
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"
}

variable "far_write_header_name" {
  description = "Name of the header that write requests must carry; the WAF blocks write requests without its expected value"
  type        = string
  default     = "x-far-write-token"
}

variable "waf_rate_limit" {
  description = "Maximum number of requests from one IP address in a 5-minute window"
  type        = number
  default     = 2000
}

variable "waf_validate_rate_limit" {
  description = "Maximum number of POST /applications/validate* requests from one IP address in a 5-minute window"
  type        = number
  default     = 100
}

variable "waf_log_retention_days" {
  description = "Retention of the WAF logs in CloudWatch Logs, in days"
  type        = number
  default     = 90
}

variable "certificate_arn" {
  description = "ARN of the ACM certificate for the ALB HTTPS listener. If empty, the ALB controller discovers the certificate by host"
  type        = string
  default     = ""
}

variable "ingress_extra_annotations" {
  description = "Additional annotations for the mgr-applications ingress (e.g. alb.ingress.kubernetes.io/inbound-cidrs). A key that matches a built-in annotation overrides its value"
  type        = map(string)
  default     = {}
}
