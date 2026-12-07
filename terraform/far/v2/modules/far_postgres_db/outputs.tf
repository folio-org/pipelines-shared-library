output "ebs_volume_id" {
  description = "ID of the AWS EBS volume backing the PostgreSQL database."
  value       = aws_ebs_volume.postgres.id
}

output "persistent_volume_name" {
  description = "Name of the Kubernetes PersistentVolume."
  value       = kubernetes_persistent_volume_v1.postgres.metadata[0].name
}

output "persistent_volume_claim_name" {
  description = "Name of the PersistentVolumeClaim used by the PostgreSQL StatefulSet."
  value       = kubernetes_persistent_volume_claim_v1.postgres.metadata[0].name
}

output "statefulset_name" {
  description = "Name of the PostgreSQL StatefulSet; referencing it makes a resource wait for PostgreSQL."
  value       = kubernetes_stateful_set_v1.postgres.metadata[0].name
}

output "db_secret_name" {
  description = "Name of the Kubernetes secret with the database connection settings of mgr-applications."
  value       = kubernetes_secret_v1.app.metadata[0].name
}

output "credentials_name" {
  description = "Name of the Secrets Manager secret or SSM parameter with the database credentials."
  value       = local.credentials_name
}

output "credentials_store" {
  description = "AWS service that keeps the database credentials."
  value       = var.credentials_store
}
