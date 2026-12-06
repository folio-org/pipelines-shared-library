# FOLIO Application Registry (FAR) Terraform Module, v2

v1 of this stack is in [`../v1`](../v1/README.md). To move a v1 deployment to v2 without recreating its volume, see
[MIGRATION.md](./MIGRATION.md).

## Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Variables](#variables)
- [Credentials](#credentials)
- [Write Protection](#write-protection)
- [Usage](#usage)
- [Known Limitations](#known-limitations)
- [Recovery Procedures](#recovery-procedures)

## Overview

This Terraform module deploys the FOLIO Application Registry (FAR) to the `rancher` EKS cluster: a PostgreSQL database
on an encrypted EBS volume with daily snapshots, and mgr-applications in FAR mode behind its own ALB and WAF.

## Architecture

- Rancher project and Kubernetes namespace
- Encrypted EBS volume (static PV), optionally created from a snapshot, with daily DLM snapshots (180-day retention)
- PostgreSQL deployed with the Bitnami Helm chart from the `folio-helm-infrastructure` Nexus repository
- mgr-applications in FAR mode; its ingress creates a dedicated ALB (`ingress_group_name`) that targets the pods
  directly, and external-dns publishes the `domain_name` record
- WAF web ACL on the ALB: AWS managed rules, path allowlist, rate limits, write header check

![Architecture Diagram](./images/architecture.svg)

## Prerequisites

- Terraform v1.11+ (write-only attributes and ephemeral resources)
- AWS CLI with credentials for the account; the Kubernetes and Helm providers call `aws eks get-token`
- Network access to the EKS API endpoint of the cluster (its public access CIDRs are restricted)
- Rancher API token

## Variables

| Variable                 | Description                                        | Type   | Default                         |
|--------------------------|----------------------------------------------------|--------|---------------------------------|
| `cluster_name`           | EKS cluster name                                   | string | rancher                         |
| `project_name`           | Kubernetes namespace name and Rancher project name | string | folio-applications-registry     |
| `domain_name`            | Domain name for the application                    | string | far.ci.folio.org                |
| `aws_region`             | AWS region for resources                           | string | us-west-2                       |
| `rancher_server_url`     | Rancher API URL                                    | string | https://rancher.ci.folio.org/v3 |
| `rancher_token_key`      | Rancher API token                                  | string |                                 |
| `snapshot_id`            | EBS snapshot to create the database volume from    | string | null                            |

| Optional variable                | Description                                                                                                  | Default                                 |
|----------------------------------|--------------------------------------------------------------------------------------------------------------|-----------------------------------------|
| `credentials_store`              | Where the database credentials are kept: `secretsmanager` or `ssm`                                          | secretsmanager                          |
| `db_password_override`           | Ephemeral; password of `far_admin` to write instead of a generated one                                      | null                                    |
| `db_superuser_password_override` | Ephemeral; password of `postgres` to write instead of a generated one                                       | null                                    |
| `mgr_chart_version`              | mgr-applications chart version; null installs the latest version from `folio-helm-v2`                       | null                                    |
| `mgr_app_image_repository`       | mgr-applications image repository                                                                            | folioorg/mgr-applications               |
| `mgr_app_image_tag`              | mgr-applications image tag; not older than the version that migrated the database                           | 4.0.5                                   |
| `mgr_app_image_digest`           | Optional mgr-applications image digest; the image is pulled by digest when set                              | ""                                      |
| `postgres_chart_repository`      | Helm repository of the PostgreSQL chart                                                                      | folio-helm-infrastructure (Nexus)       |
| `postgres_chart_version`         | PostgreSQL chart version                                                                                     | 16.7.27                                 |
| `postgres_image_*`               | PostgreSQL image registry, repository, tag and optional digest                                               | docker.io/bitnamilegacy/postgresql:16.4.0 |
| `ebs_encrypted`                  | Encrypt the EBS volume; keep `false` to adopt an unencrypted v1 volume                                       | true                                    |
| `enable_waf`                     | WAF web ACL with the write header check on the ALB                                                           | true                                    |
| `ingress_group_name`             | ALB ingress group                                                                                            | far                                     |
| `ssl_policy`                     | TLS policy of the HTTPS listener                                                                             | ELBSecurityPolicy-TLS13-1-2-2021-06     |
| `far_write_header_name`          | Header that write requests must carry                                                                        | x-far-write-token                       |
| `waf_rate_limit`                 | Requests per IP in 5 minutes                                                                                 | 2000                                    |
| `waf_validate_rate_limit`        | `POST /applications/validate*` requests per IP in 5 minutes                                                  | 100                                     |
| `certificate_arn`                | ACM certificate for the HTTPS listener; empty lets the ALB controller discover it by host                   | ""                                      |
| `ingress_extra_annotations`      | Additional ingress annotations; a built-in key is overridden                                                 | {}                                      |
| `rancher_cluster_id`             | Rancher cluster ID; `local` for the `rancher` cluster, otherwise looked up by name                          | null                                    |
| `dlm_execution_role_arn`         | Existing IAM role for the DLM policy; the DLM role and its policies are not created when set                | null                                    |
| `postgres_extra_helm_values`     | Additional YAML for the PostgreSQL release, applied after the built-in values                               | ""                                      |

For a complete list of variables, see the `variables.tf` file.

## Credentials

The database credentials are kept in `/<cluster_name>/<project_name>/v2/postgres-credentials`: a Secrets Manager
secret or, with `credentials_store = "ssm"`, an SSM SecureString. It is the source of the Kubernetes secrets:

- `<project_name>-postgres-credentials`: `DB_*` settings for mgr-applications
- `<project_name>-postgres-auth`: `postgres-password` and `password` for the PostgreSQL chart

The passwords are generated as ephemeral values and written with write-only attributes, so they are not stored in the
Terraform state. A plain `terraform apply` never changes them: Terraform writes them only when the store or a Kubernetes
secret is created and when `time_static.credentials_rotation` is replaced; on other runs the generated values are
discarded. To rotate the passwords, see [RECOVERY.md](./RECOVERY.md#5-rotate-the-database-passwords).
`db_password_override` and `db_superuser_password_override` replace the generated values, e.g. with the passwords of a
database restored from a snapshot; they take effect only on such a write.

The default store is Secrets Manager: reading a secret needs `secretsmanager:GetSecretValue`, which the AWS
`ReadOnlyAccess` policy does not grant. An SSM SecureString under the default `aws/ssm` key can be read by anyone with
`ssm:GetParameter`, `ReadOnlyAccess` included.

## Write Protection

The WAF lets through:

- `GET` and `HEAD` requests to `/applications*` and `/modules*`
- `POST /applications/validate`, `/applications/validate-interfaces` and `/applications/validate-descriptors`
- `GET /admin/health`

Other paths get `404`. Other methods on `/applications*` and `/modules*` get `403` unless the request carries the header
`far_write_header_name` with the expected value:

```bash
curl -X POST "https://far.ci.folio.org/applications?check=false" \
  -H "Content-Type: application/json" \
  -H "x-far-write-token: $FAR_WRITE_TOKEN" \
  -d @descriptor.json
```

The value is generated by `random_password.far_write_header` and copied to the SSM SecureString
`/<cluster_name>/<project_name>/v2/far-write-header`. It is redacted from the WAF logs.

With `enable_waf = false` no web ACL, write header or WAF log group is created, and writes are not restricted by the
stack. Restrict access to the ALB by other means, e.g. with `ingress_extra_annotations`:

```hcl
ingress_extra_annotations = {
  "alb.ingress.kubernetes.io/inbound-cidrs" = "203.0.113.0/24,198.51.100.0/24"
}
```

## Usage

1. **Configure variables** in a `*.tfvars` file (not committed):
   ```hcl
   rancher_token_key = "token-xxxxx"
   snapshot_id       = "snap-0123456789abcdef0"
   ```

2. **Initialize, plan and apply.** `rancher_token_key` and the password overrides are ephemeral and are not kept in a
   saved plan, so apply directly rather than from `plan -out`:
   ```bash
   terraform init
   terraform plan -input=false -var-file=far.tfvars
   terraform apply -input=false -var-file=far.tfvars
   ```
   When the volume is created from a snapshot of a database whose passwords are not in the credentials store,
   pass them on this apply as described in [RECOVERY.md](./RECOVERY.md#2-restore-the-database-from-a-snapshot).

3. **Verify the deployment**
   ```bash
   kubectl get pods -n folio-applications-registry
   curl -s https://far.ci.folio.org/admin/health
   ```

4. **Hand over the write header** to the clients that publish to FAR (with `enable_waf = true`):
   ```bash
   aws ssm get-parameter --name "$(terraform output -raw write_header_parameter)" \
     --with-decryption --query Parameter.Value --output text
   ```

## Known Limitations

- The write header value is stored in the Terraform state and in the WAF web ACL configuration. It is a temporary
  measure until writes are authorized with ALB JWT validation, which needs a newer AWS Load Balancer Controller.
- The WAF on an ALB inspects only the first 8 KB of a request body; `SizeRestrictions_BODY` of the common rule set is
  set to count because application descriptors are larger.
- NetworkPolicies are not enforced in the cluster. Pods inside the cluster can reach the mgr-applications and
  PostgreSQL services directly, bypassing the WAF.
- The PostgreSQL image comes from the frozen `bitnamilegacy` repository.

## Recovery Procedures

See [RECOVERY.md](./RECOVERY.md): Kubernetes resources lost, restore from a snapshot, releases or secrets lost,
password rotation and write header rotation.
