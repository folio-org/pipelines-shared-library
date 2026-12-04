variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "AWS region where the GuardDuty detector is enabled"
}

variable "findings_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region whose default event bus receives the findings"
}

variable "detector_features" {
  type = set(string)
  default = [
    "S3_DATA_EVENTS",
    "EKS_AUDIT_LOGS",
    "EBS_MALWARE_PROTECTION",
    "RDS_LOGIN_EVENTS",
    "LAMBDA_NETWORK_LOGS"
  ]
  description = "GuardDuty detector features to enable"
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
