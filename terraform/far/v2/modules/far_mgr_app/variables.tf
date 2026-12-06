variable "domain_name" {
  description = "Domain name for the applications"
  type        = string
}

variable "chart_version" {
  description = "Version of the mgr-applications Helm chart; null installs the latest version from the repository"
  type        = string
  default     = null
}

variable "namespace_id" {
  description = "Id of Kubernetes namespace"
  type        = string
}

variable "db_secret_name" {
  description = "Name of the Kubernetes secret containing database credentials"
  type        = string
  sensitive   = true
}

variable "dependencies" {
  description = "List of resources this chart depends on"
  type        = list(any)
  default     = []
}

variable "image_repository" {
  description = "Docker repository for the mgr-applications image"
  type        = string
  default     = "folioorg/mgr-applications"
}

variable "image_tag" {
  description = "Docker tag for the mgr-applications image"
  type        = string
  default     = "4.0.5"
}

variable "image_digest" {
  description = "Optional digest of the mgr-applications image; when set, the image is pulled by digest"
  type        = string
  default     = ""
}

variable "memory_limit" {
  description = "Memory limit for the application pod"
  type        = string
  default     = "2048Mi"
}

variable "memory_request" {
  description = "Memory request for the application pod"
  type        = string
  default     = "1536Mi"
}

variable "autoscaling_enabled" {
  description = "Enable horizontal pod autoscaling"
  type        = bool
  default     = true
}

variable "autoscaling_min_replicas" {
  description = "Minimum number of pod replicas for autoscaling"
  type        = number
  default     = 1
}

variable "autoscaling_max_replicas" {
  description = "Maximum number of pod replicas for autoscaling"
  type        = number
  default     = 3
}

variable "autoscaling_target_memory_utilization" {
  description = "Target memory utilization percentage for autoscaling"
  type        = number
  default     = 50
}

variable "extra_java_opts" {
  description = "List of additional Java options for the application"
  type        = list(string)
  default = [
    "-Dlogging.level.root=INFO -Dsecure_store=AwsSsm -Dsecure_store_props=/usr/ms/aws_ss.properties",
    "-XX:MaxRAMPercentage=70.0"
  ]
}

variable "ingress_group_name" {
  description = "ALB ingress group of the mgr-applications ingress."
  type        = string
}

variable "ssl_policy" {
  description = "TLS security policy of the ALB HTTPS listener."
  type        = string
}

variable "waf_acl_arn" {
  description = "ARN of the WAF web ACL to attach to the ALB; null attaches none."
  type        = string
  default     = null
}

variable "certificate_arn" {
  description = "ARN of the ACM certificate for the ALB HTTPS listener. If empty, the ALB controller discovers the certificate by host."
  type        = string
  default     = ""
}

variable "ingress_extra_annotations" {
  description = "Additional annotations for the ingress (e.g. alb.ingress.kubernetes.io/inbound-cidrs). A key that matches a built-in annotation overrides its value."
  type        = map(string)
  default     = {}
}
