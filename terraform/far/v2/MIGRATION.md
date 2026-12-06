# Migrating FAR from v1 to v2

The procedure moves a deployment from [`../v1`](../v1) to this stack and keeps its EBS volume, so the data stays where
it is. The volume is handed over from the v1 state to the v2 state; the rest is recreated. FAR is unavailable from the
`destroy` in step 3 until the v2 apply in step 5 is done, usually a few minutes.

The PersistentVolume, PersistentVolumeClaim, StorageClass, database secret and Helm release names are the same in both
stacks, and the v2 volume keeps the v1 `Name` tag, so the DLM backups continue on the same volume.

## What changes for a v1 deployment

| Area                  | v1                                                     | v2                                                                     |
|-----------------------|--------------------------------------------------------|------------------------------------------------------------------------|
| Database credentials  | `/<cluster>/<namespace>/postgres-credentials`, value in the state | `/<cluster>/<namespace>/v2/postgres-credentials`, not in the state |
| Superuser password    | same as the application password                        | separate password                                                      |
| Password rotation     | not supported                                          | `-replace` of `time_static.credentials_rotation`, see RECOVERY.md      |
| Kubernetes secret     | `rancher2_secret_v2`                                   | `kubernetes_secret_v1` (two secrets, written from the store)           |
| PostgreSQL chart      | `oci://registry-1.docker.io/bitnamicharts` 16.7.21     | `folio-helm-infrastructure` 16.7.27 (`postgres_chart_*`)               |
| Ingress               | ALB group `rancher`                                    | ALB group `far` (`ingress_group_name`), TLS policy `ssl_policy`        |
| WAF                   | none                                                   | `enable_waf = true` by default; set `false` to keep v1 behaviour       |
| mgr-applications chart| fixed version                                          | latest version unless `mgr_chart_version` is set                       |

## 1. Prepare

Run these in the v1 directory with its backend and tfvars.

1. Save the database password. In v1 the `postgres` superuser has the same password as `far_admin`:
   ```bash
   # credentials_store = "ssm"
   aws ssm get-parameter --name "/<cluster>/<namespace>/postgres-credentials" --with-decryption \
     --query Parameter.Value --output text | jq -r .DB_PASSWORD
   # credentials_store = "secretsmanager"
   aws secretsmanager get-secret-value --secret-id "/<cluster>/<namespace>/postgres-credentials" \
     --query SecretString --output text | jq -r .DB_PASSWORD
   ```
   With `existing_secret_name` set in v1, read that secret or parameter instead.
2. Note the volume ID and the snapshot it was created from (empty if none):
   ```bash
   terraform state show module.far_postgres_helm.aws_ebs_volume.postgres | grep -E '^\s+(id|snapshot_id|encrypted) '
   ```
3. Note the mgr-applications image in use. v2 must not run an older version than the one that migrated the database.

## 2. Prepare the v2 configuration

Use a **separate** state for v2: a backend key that differs from the v1 one. Pointing v2 at the v1 state would make
Terraform treat the v1 resources as its own.

Start the v2 tfvars from the v1 ones and set:

```hcl
ebs_encrypted = false                    # the v1 volume is not encrypted, unless step 1.2 showed encrypted = true
snapshot_id   = "<snapshot_id from step 1.2>" # or leave unset if it was empty; a different value replaces the volume
credentials_store = "<as in v1>"

mgr_app_image_repository = "<as in v1>"
mgr_app_image_tag        = "<as in v1 or newer>"

enable_waf         = false               # keep v1 write behaviour; true adds the WAF and the write header
ingress_group_name = "<v1 group, e.g. rancher>" # to stay on the same ALB; leave the default for a dedicated ALB
```

Variables that v1 deployments set, such as `rancher_cluster_id`, `dlm_execution_role_arn`, `postgres_extra_helm_values`,
`certificate_arn`, `ingress_extra_annotations` and `tags`, keep their meaning. `existing_secret_name` no longer exists;
the passwords are passed as overrides instead (step 5).

If the v2 ALB group is shared with other ingresses, keep `ssl_policy` the same as theirs: the ALB listener settings
apply to the whole group.

## 3. Release the volume from v1

In the v1 directory, take the volume and the credentials store out of the v1 state, then destroy the rest:

```bash
terraform state rm module.far_postgres_helm.aws_ebs_volume.postgres
terraform state rm 'module.far_postgres_helm.aws_ssm_parameter.postgres_credentials[0]'       # credentials_store = "ssm"
terraform state rm 'module.far_postgres_helm.aws_secretsmanager_secret.postgres_credentials[0]' \
  'module.far_postgres_helm.aws_secretsmanager_secret_version.postgres_credentials[0]'        # credentials_store = "secretsmanager"
terraform destroy
```

Skip the store lines that are not in the state (e.g. with `existing_secret_name`). The destroy removes the Helm
releases, the PersistentVolume (its `Retain` policy leaves the EBS volume alone), the claim, the StorageClass, the
namespace and project and the DLM policy; the EBS volume and its snapshots stay. Check that the volume is `available`:

```bash
aws ec2 describe-volumes --volume-ids <volume-id> --query 'Volumes[0].State'
```

## 4. Import the volume into v2

In the v2 directory:

```bash
terraform init
terraform import module.far_postgres_helm.aws_ebs_volume.postgres <volume-id>
terraform plan -var-file=<v2 tfvars>
```

The plan must not replace `module.far_postgres_helm.aws_ebs_volume.postgres` (only tag updates are expected). If it does,
fix `ebs_encrypted`, `snapshot_id`, `volume_size` or `volume_type` to match the volume.

## 5. Apply v2 with the v1 password

```bash
export TF_VAR_db_password_override='<password from step 1.1>'
export TF_VAR_db_superuser_password_override='<password from step 1.1>'
terraform apply -var-file=<v2 tfvars>
unset TF_VAR_db_password_override TF_VAR_db_superuser_password_override
```

## 6. Verify

- `terraform output -raw ebs_volume_id` is the volume ID from step 1.2.
- `curl -s https://<fqdn>/admin/health` is `UP`, and `GET /applications` returns the data.
- With `enable_waf = true`: writes need the write header; hand its value over to the clients, see
  [README](./README.md#write-protection).

## 7. Clean up

1. Delete the v1 credentials store (`/<cluster>/<namespace>/postgres-credentials`), unless it came from
   `existing_secret_name` and is used elsewhere.
2. Rotate the passwords, see [RECOVERY.md](./RECOVERY.md#5-rotate-the-database-passwords). This also gives the
   superuser its own password.
3. Optional: move to an encrypted volume by restoring a snapshot with `ebs_encrypted = true`, see
   [RECOVERY.md](./RECOVERY.md#2-restore-the-database-from-a-snapshot). This replaces the volume and needs a short
   downtime.
