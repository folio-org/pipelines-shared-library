output "fqdn" {
  description = "FQDN of the FAR application."
  value       = module.far_mgr_app_helm.fqdn_mgr_applications
}

output "db_secret_name" {
  description = "Name of the Kubernetes secret with the database connection settings of mgr-applications."
  value       = module.far_postgres_helm.db_secret_name
}

output "db_credentials_name" {
  description = "Secrets Manager secret or SSM parameter with the database credentials."
  value       = module.far_postgres_helm.credentials_name
}

output "db_credentials_store" {
  description = "AWS service that keeps the database credentials (secretsmanager or ssm)."
  value       = module.far_postgres_helm.credentials_store
}

output "ebs_volume_id" {
  description = "ID of the EBS volume backing the PostgreSQL database."
  value       = module.far_postgres_helm.ebs_volume_id
}

output "waf_web_acl_arn" {
  description = "ARN of the WAF web ACL attached to the FAR ALB."
  value       = one(aws_wafv2_web_acl.far[*].arn)
}

output "write_header_name" {
  description = "Header that write requests must carry."
  value       = var.enable_waf ? var.far_write_header_name : null
}

output "write_header_parameter" {
  description = "SSM parameter with the value of the write header."
  value       = one(aws_ssm_parameter.far_write_header[*].name)
}
