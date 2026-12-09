# Jenkins Infrastructure

> **_NOTE:_**
> Before commit changes in scripts do not forget to format and validate
> ```shell
> terraform fmt
> terraform validate
> ```

This Terraform module provisions the **entire Jenkins infrastructure**, including networking, compute resources, and backups.


## **📌 Table of Contents**
- [Features](#features)
- [Prerequisites](#prerequisites)
- [Install](#install)
- [Destroy](#destroy)
- [Access to the controller](#access-to-the-controller)
- [Inputs](#inputs)
- [Outputs](#outputs)
- [Upgrade Jenkins Version](#upgrade-jenkins-version)
- [Graph](#graph)
- [Post-Deployment Steps](#post-deployment-steps)

## **Features**

- **Creates a VPC** with public and private subnets, NAT gateway and peering to `folio-rancher-vpc`
- **Deploys Jenkins on EC2** (private subnet) with an attached encrypted EBS volume
- **Sets up an ALB** with HTTPS (TLS 1.3 policy), access logs to S3 and AWS WAF (managed rules + rate limit, Count mode)
- **Restricts public paths on the ALB**: `/cli` is blocked, `/github-webhook` is accepted only from GitHub hook IP ranges
- **Configures Route53 DNS records** for Jenkins
- **Automates Jenkins backups** with daily encrypted EBS snapshots (AWS DLM)
- **Supports EBS volume restoration** from a snapshot

## **Prerequisites**

- Terraform >= 1.10.0 (state locking via S3 lock file, `use_lockfile`)
- AWS credentials with an MFA session (`EnforceMFA` policy)
- AWS CLI + [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) for shell access

## **Install**

All inputs have defaults for the FOLIO environment, no tfvars are required.

```shell
terraform init
terraform plan -input=false -out tfplan
terraform apply -input=false tfplan
```

## **Destroy**
```shell
terraform destroy
```

## **Access to the controller**

There is no bastion host and no SSH key: use AWS Systems Manager Session Manager.

```shell
aws ssm start-session --target $(terraform output -raw jenkins_instance_id)
```

Initial admin password: `sudo cat /var/lib/jenkins/secrets/initialAdminPassword`.

## **Inputs**

| Name                  | Description                                          | Type           | Default                         |
|-----------------------|------------------------------------------------------|----------------|---------------------------------|
| `prefix`              | Prefix for naming AWS resources                      | `string`       | `"folio"`                       |
| `region`              | AWS region for resource deployment                   | `string`       | `"us-west-2"`                   |
| `vpc_cidr`            | CIDR block for the VPC                               | `string`       | `"192.168.0.0/16"`              |
| `ami_id`              | Amazon Linux 2023 x86_64 AMI ID                      | `string`       | pinned AL2023 AMI               |
| `instance_type`       | EC2 instance type for Jenkins                        | `string`       | `"m7a.xlarge"`                  |
| `volume_size`         | Size of the Jenkins EBS volume (GB)                  | `number`       | `500`                           |
| `volume_type`         | Type of the Jenkins EBS volume                       | `string`       | `"gp3"`                         |
| `enable_restore`      | Whether to restore from an EBS snapshot              | `bool`         | `false`                         |
| `restore_snapshot_id` | Snapshot ID for restoring the EBS volume             | `string`       | `""`                            |
| `jenkins_version`     | Jenkins LTS version to install                       | `string`       | `"2.580.3"`                     |
| `route53_zone_id`     | Route53 Hosted Zone ID                               | `string`       | `ci.folio.org` zone             |
| `route53_record_name` | Fully qualified domain name for Jenkins              | `string`       | `"jenkins.ci.folio.org"`        |
| `certificate_arn`     | ARN of the SSL certificate for ALB                   | `string`       | `*.ci.folio.org` ACM cert       |
| `github_hook_cidrs`   | IPv4 ranges allowed to call `/github-webhook`; empty = the IPv4 `hooks` ranges of https://api.github.com/meta | `list(string)` | `[]` |
| `tags`                | Tags for AWS resources                               | `map(any)`     | `{Terraform, Project, Team}`    |

By default the ranges are read from the GitHub meta API at plan time, so a `terraform apply` picks up a change of
GitHub's `hooks` ranges. When the number of ranges changes, the ALB allow rules (3 ranges each) are recreated, which
can reject webhook deliveries for a few seconds. Set `github_hook_cidrs` to pin the list:
```shell
curl -s https://api.github.com/meta | jq '.hooks | map(select(contains(":") | not))'
```

## **Outputs**

| Name                     | Description                                  |
|--------------------------|----------------------------------------------|
| `jenkins_ec2_public_dns` | Fully qualified domain name for Jenkins      |
| `jenkins_instance_id`    | ID of the Jenkins EC2 instance (SSM target)  |

## **Upgrade Jenkins version**
1. Check release notes for the latest Jenkins version [here](https://www.jenkins.io/changelog-stable/)
2. Open a session on the controller (see [Access to the controller](#access-to-the-controller)) and stop Jenkins service
```shell
sudo systemctl stop jenkins
```
3. Backup current Jenkins binaries
```shell
sudo mv /usr/share/java/jenkins.war /usr/share/java/jenkins.war.bak
```
4. Download the new Jenkins version
```shell
cd /usr/share/java
wget https://get.jenkins.io/war-stable/${version}/jenkins.war
```
5. Start Jenkins service
```shell
sudo systemctl start jenkins
```
6. Login to UI and check that new version is installed
7. Navigate to Jenkins -> Manage Jenkins -> Manage Plugins -> Updates and install the latest plugins
8. If all is working fine, delete the old Jenkins binaries
```shell
sudo rm /usr/share/java/jenkins.war.bak
```
9. Update `jenkins_version` default in `variables.tf`

## **Graph**

![Infrastructure Graph](./images/graph.svg)

## **Post-Deployment Steps**

[Configure Jenkins Kubernetes Cloud](./jenkins-agents.md)
