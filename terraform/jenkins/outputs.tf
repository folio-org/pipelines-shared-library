output "jenkins_ec2_public_dns" {
  description = "Public DNS of Jenkins via ALB (Route53 record)."
  value       = module.route53.fqdn
}

output "jenkins_instance_id" {
  description = "Jenkins EC2 instance ID (aws ssm start-session --target <id>)."
  value       = module.jenkins_ec2.instance_id
}
