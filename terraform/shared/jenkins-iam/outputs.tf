output "user_name" {
  value       = aws_iam_user.jenkins.name
  description = "IAM user (programmatic access only, no console login profile)"
}

output "user_arn" {
  value       = aws_iam_user.jenkins.arn
  description = "IAM user ARN"
}

output "role_arn" {
  value       = aws_iam_role.provisioner.arn
  description = "Role holding the pipeline permissions; the user can assume it"
}

output "policy_arns" {
  value       = { for k, p in aws_iam_policy.this : k => p.arn }
  description = "Managed policies attached to the role (and to the user when attach_policies_to_user = true)"
}
