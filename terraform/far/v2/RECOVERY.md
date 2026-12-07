# FOLIO Application Registry (FAR) Recovery Procedures

Run every command from `terraform/far/v2` with the tfvars of the deployment. The Kubernetes and Helm providers need access
to the EKS API, so run Terraform from an address that the cluster endpoint allows.

Common names (defaults):

| Item                        | Value                                                                    |
|-----------------------------|--------------------------------------------------------------------------|
| Namespace                   | `folio-applications-registry`                                            |
| Credentials store           | `/rancher/folio-applications-registry/v2/postgres-credentials` (Secrets Manager secret or SSM parameter, see `credentials_store`) |
| Write header parameter      | `/rancher/folio-applications-registry/v2/far-write-header`               |
| PostgreSQL pod              | `postgres-postgresql-0`, container `postgresql`                          |
| mgr-applications pods       | `app.kubernetes.io/name=mgr-applications`                                |
| Volume Terraform address    | `module.far_postgres_helm.aws_ebs_volume.postgres`                       |
| Rotation Terraform address  | `module.far_postgres_helm.time_static.credentials_rotation`              |

`psql` inside the PostgreSQL pod connects over the local socket without a password.

Do not use `terraform destroy -target` on resources of `module.far_postgres_helm`. A targeted destroy also destroys
everything that depends on the target, and the mgr-applications release depends on the PostgreSQL StatefulSet and,
through it, on the volume, the PV and PVC, the Kubernetes secrets and the credentials store. Destroying the release
removes its ingress and the ALB; the next apply creates a new ALB with a new DNS name. To remove one resource, take it
out of the state with `terraform state rm` and delete it with `kubectl` or the AWS CLI; to recreate one, use
`terraform apply -replace=<address>`, which does not touch its dependents.

Reading the credentials, whichever store keeps them:
```bash
far_credentials() {
  local name; name=$(terraform output -raw db_credentials_name)
  if [ "$(terraform output -raw db_credentials_store)" = "ssm" ]; then
    aws ssm get-parameter --name "$name" --with-decryption --query Parameter.Value --output text
  else
    aws secretsmanager get-secret-value --secret-id "$name" --query SecretString --output text
  fi
}
```

## Table of Contents

1. [Kubernetes resources lost, EBS volume exists](#1-kubernetes-resources-lost-ebs-volume-exists)
2. [Restore the database from a snapshot](#2-restore-the-database-from-a-snapshot)
3. [PostgreSQL or mgr-applications workload lost](#3-postgresql-or-mgr-applications-workload-lost)
4. [Kubernetes secrets lost](#4-kubernetes-secrets-lost)
5. [Rotate the database passwords](#5-rotate-the-database-passwords)
6. [Rotate the write header](#6-rotate-the-write-header)
7. [Recreate the stack and keep the data](#7-recreate-the-stack-and-keep-the-data)

## 1. Kubernetes resources lost, EBS volume exists

The PV, PVC, secrets, the PostgreSQL StatefulSet or the mgr-applications release were deleted, for example together with the cluster, while the EBS volume and the
credentials store remain.

1. Check that the volume is `available`:
   ```bash
   aws ec2 describe-volumes --volume-ids "$(terraform output -raw ebs_volume_id)" --query 'Volumes[0].State'
   ```
2. Remove the lost Kubernetes and Rancher resources from the state, so that Terraform creates them again:
   ```bash
   terraform state list | grep -E 'kubernetes_|helm_release|rancher2_'
   terraform state rm <address> ...
   ```
3. Apply. The secrets are created from the credentials store, so the passwords match the database:
   ```bash
   terraform apply
   ```
4. Check the pods and the service:
   ```bash
   kubectl get pv,pvc,pods -n folio-applications-registry
   curl -s https://far.ci.folio.org/admin/health
   ```

## 2. Restore the database from a snapshot

The volume is replaced with a new one created from a snapshot. The old volume is left in AWS until it is deleted manually.

Only snapshots of a volume written by the official `postgres` image can be restored this way. Snapshots taken while the
database ran the Bitnami image (v1, and v2 before the switch to the official image) keep the data directory in the
Bitnami layout, without `postgresql.conf` and `pg_hba.conf`, and the official image does not start on them. Restore such
a snapshot to a separate volume, start the Bitnami image on it and move the data with `pg_dump`/`pg_restore`, as in
[MIGRATION.md](./MIGRATION.md).

1. Find the snapshot. DLM snapshots carry the `Name` tag of the volume:
   ```bash
   aws ec2 describe-snapshots --owner-ids self \
     --filters "Name=tag:Name,Values=rancher-folio-applications-registry-postgres-ebs" \
     --query 'reverse(sort_by(Snapshots,&StartTime))[:10].[SnapshotId,StartTime]' --output table
   ```
2. If the stack is running, stop PostgreSQL and mgr-applications. The apply replaces the PV and the PVC, and Kubernetes
   does not delete them while a pod uses them; the apply would wait until it times out:
   ```bash
   kubectl scale statefulset postgres-postgresql -n folio-applications-registry --replicas=0
   kubectl scale deployment -n folio-applications-registry -l app.kubernetes.io/name=mgr-applications --replicas=0
   ```
   The apply starts PostgreSQL again; mgr-applications is started in step 6.
3. If the stack already manages a volume, remove it from the state; `prevent_destroy` blocks the replacement otherwise:
   ```bash
   terraform state rm module.far_postgres_helm.aws_ebs_volume.postgres
   ```
4. Set `snapshot_id = "<snapshot-id>"` in the tfvars. The mgr-applications image must not be older than the version
   that migrated the database in the snapshot (`mgr_app_image_repository`, `mgr_app_image_tag`).
5. The database keeps the passwords that it had when the snapshot was taken. Ephemeral variables are not kept in a saved
   plan, so apply directly instead of `plan -out`.
   - If they are the passwords in the credentials store, apply:
     ```bash
     terraform apply
     ```
   - On the first deployment of the stack, pass the passwords of the snapshot; they are written when the store is
     created:
     ```bash
     export TF_VAR_db_password_override='<far_admin password of the snapshot>'
     export TF_VAR_db_superuser_password_override='<postgres password of the snapshot>'
     terraform apply
     unset TF_VAR_db_password_override TF_VAR_db_superuser_password_override
     ```
   - If the stack exists and the snapshot predates a rotation, pass them the same way and add
     `-replace=module.far_postgres_helm.time_static.credentials_rotation` to the apply.

   Then rotate the passwords, see [5](#5-rotate-the-database-passwords).
6. Start mgr-applications, if it was stopped in step 2, and check the data. The autoscaler does not scale a deployment
   up from zero replicas:
   ```bash
   kubectl scale deployment -n folio-applications-registry -l app.kubernetes.io/name=mgr-applications --replicas=1
   kubectl exec -n folio-applications-registry postgres-postgresql-0 -c postgresql -- \
     psql -U far_admin -d far_db -c 'SELECT count(*) FROM application;'
   curl -s 'https://far.ci.folio.org/applications?limit=1' | jq .totalRecords
   ```
7. Delete the old volume when it is no longer needed.

## 3. PostgreSQL or mgr-applications workload lost

Recreate the PostgreSQL StatefulSet or the mgr-applications release:
```bash
terraform apply -replace=module.far_postgres_helm.kubernetes_stateful_set_v1.postgres
terraform apply -replace=module.far_mgr_app_helm.helm_release.far_mgr_app
```

## 4. Kubernetes secrets lost

The secrets are written from the credentials store when they are created:
```bash
terraform apply \
  -replace=module.far_postgres_helm.kubernetes_secret_v1.app \
  -replace=module.far_postgres_helm.kubernetes_secret_v1.auth
kubectl rollout restart deployment -n folio-applications-registry -l app.kubernetes.io/name=mgr-applications
```

## 5. Rotate the database passwords

Replacing `time_static.credentials_rotation` makes Terraform generate new passwords and write them to the credentials
store and the Kubernetes secrets. A plain `terraform apply` never does that. The database keeps the old passwords until
they are changed in PostgreSQL, so mgr-applications is stopped for the rotation. PostgreSQL reads the mounted
passwords only when it initializes an empty volume.

1. Stop mgr-applications:
   ```bash
   kubectl scale deployment -n folio-applications-registry -l app.kubernetes.io/name=mgr-applications --replicas=0
   ```
2. Write new passwords:
   ```bash
   terraform apply -replace=module.far_postgres_helm.time_static.credentials_rotation
   ```
3. Set them in PostgreSQL; the SQL goes through stdin, so the passwords do not appear in process arguments:
   ```bash
   far_credentials | jq -r --arg q "'" \
     '"ALTER ROLE far_admin PASSWORD \($q)\(.DB_PASSWORD)\($q);",
      "ALTER ROLE postgres PASSWORD \($q)\(.DB_SUPERUSER_PASSWORD)\($q);"' \
     | kubectl exec -i -n folio-applications-registry postgres-postgresql-0 -c postgresql -- \
         psql -v ON_ERROR_STOP=1 -U postgres
   ```
4. Start mgr-applications. The autoscaler does not scale a deployment up from zero replicas:
   ```bash
   kubectl scale deployment -n folio-applications-registry -l app.kubernetes.io/name=mgr-applications --replicas=1
   ```
5. Check that the old passwords no longer work.

## 6. Rotate the write header

```bash
terraform apply -replace=random_password.far_write_header
aws ssm get-parameter --name /rancher/folio-applications-registry/v2/far-write-header \
  --with-decryption --query Parameter.Value --output text
```
Put the new value into the secret of the clients that publish to FAR. Writes with the old value are rejected right
after the apply.

## 7. Recreate the stack and keep the data

The passwords are not in the Terraform state, so a recreated stack cannot restore them: without overrides it writes new
generated passwords, which the existing database does not have.

1. Save the current passwords before anything is destroyed, e.g. in a password manager:
   ```bash
   far_credentials | jq -r '.DB_PASSWORD, .DB_SUPERUSER_PASSWORD'
   ```
2. Keep the data and the credentials store out of the destroy (they are protected with `prevent_destroy`):
   ```bash
   terraform state rm \
     module.far_postgres_helm.aws_ebs_volume.postgres \
     'module.far_postgres_helm.aws_secretsmanager_secret.postgres_credentials[0]' \
     'module.far_postgres_helm.aws_secretsmanager_secret_version.postgres_credentials[0]'
   # with credentials_store = "ssm" remove 'module.far_postgres_helm.aws_ssm_parameter.postgres_credentials[0]' instead
   terraform destroy
   ```
3. Before the next apply, import the kept resources. Their names already exist, so creating them again fails:
   ```bash
   terraform import module.far_postgres_helm.aws_ebs_volume.postgres <volume-id>
   terraform import 'module.far_postgres_helm.aws_secretsmanager_secret.postgres_credentials[0]' \
     /rancher/folio-applications-registry/v2/postgres-credentials
   # with credentials_store = "ssm":
   # terraform import 'module.far_postgres_helm.aws_ssm_parameter.postgres_credentials[0]' \
   #   /rancher/folio-applications-registry/v2/postgres-credentials
   ```
   If the Secrets Manager secret was deleted, it stays recoverable for 30 days; restore it before the import, and read
   the passwords from it if they were not saved:
   ```bash
   aws secretsmanager restore-secret --secret-id /rancher/folio-applications-registry/v2/postgres-credentials
   ```
4. Apply with the saved passwords, so that the store and the Kubernetes secrets get the passwords that the database
   has:
   ```bash
   export TF_VAR_db_password_override='<saved DB_PASSWORD>'
   export TF_VAR_db_superuser_password_override='<saved DB_SUPERUSER_PASSWORD>'
   terraform apply
   unset TF_VAR_db_password_override TF_VAR_db_superuser_password_override
   ```
5. The write header is generated again by the new stack; hand the new value over to the clients, see
   [6](#6-rotate-the-write-header).

## Troubleshooting

### PV/PVC binding
```bash
kubectl patch pv folio-applications-registry-postgres-pv -p '{"spec":{"claimRef":null}}'
kubectl delete pvc folio-applications-registry-postgres-pvc -n folio-applications-registry
terraform apply
```

### mgr-applications cannot connect to the database
Compare the password in the secret with the credentials store; they must also match the password in PostgreSQL:
```bash
kubectl get secret folio-applications-registry-postgres-credentials -n folio-applications-registry \
  -o jsonpath='{.data.DB_PASSWORD}' | base64 -d | sha256sum
far_credentials | jq -r .DB_PASSWORD | sha256sum
```

### Requests blocked by the WAF
Blocked requests are logged to the `aws-waf-logs-folio-applications-registry` log group; the write header is redacted.
```bash
aws logs tail aws-waf-logs-folio-applications-registry --since 15m --filter-pattern '"BLOCK"'
```
