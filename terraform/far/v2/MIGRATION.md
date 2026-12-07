# Migrating FAR from v1 to v2

v1 runs PostgreSQL with the Bitnami image, which keeps its data directory in its own layout; v2 runs the official
`postgres` image, which cannot start on that directory. The data is therefore moved with `pg_dump`/`pg_restore` to a
new volume. The v1 volume is kept until v2 is verified, so the migration can be rolled back. FAR is unavailable from the
dump in step 3 until the restore in step 6 is done; for a database of a few hundred MB this takes minutes.

## What changes for a v1 deployment

| Area                  | v1                                                     | v2                                                                     |
|-----------------------|--------------------------------------------------------|------------------------------------------------------------------------|
| Database credentials  | `/<cluster>/<namespace>/postgres-credentials`, value in the state | `/<cluster>/<namespace>/v2/postgres-credentials`, not in the state |
| Superuser password    | same as the application password                        | separate password                                                      |
| Password rotation     | not supported                                          | `-replace` of `time_static.credentials_rotation`, see RECOVERY.md      |
| Kubernetes secret     | `rancher2_secret_v2`                                   | `kubernetes_secret_v1` (two secrets, written from the store)           |
| PostgreSQL            | Bitnami chart 16.7.21 and Bitnami image                | StatefulSet of the official `postgres` image (`postgres_image_*`)      |
| Server settings       | `postgres_extra_helm_values`                           | `postgres_parameters`                                                  |
| Volume                | the existing volume                                    | a new volume, encrypted unless `ebs_encrypted = false`                 |
| Ingress               | ALB group `rancher`                                    | ALB group `far` (`ingress_group_name`), TLS policy `ssl_policy`        |
| WAF                   | none                                                   | `enable_waf = true` by default; set `false` to keep v1 behaviour       |
| mgr-applications chart| fixed version                                          | latest version unless `mgr_chart_version` is set                       |

The DLM policy selects volumes by their `Name` tag, which is the same in both stacks, so the backups continue on the
new volume.

## 1. Prepare

In the v1 directory, with its backend and tfvars:

1. Note the volume ID; it is the rollback point:
   ```bash
   terraform output -raw ebs_volume_id
   ```
2. Note the mgr-applications image in use. v2 must not run an older version than the one that migrated the database.

## 2. Prepare the v2 configuration

Use a **separate** state for v2: a backend key that differs from the v1 one. Pointing v2 at the v1 state would make
Terraform treat the v1 resources as its own.

Start the v2 tfvars from the v1 ones, without `snapshot_id` and `existing_secret_name`, and set:

```hcl
credentials_store = "<as in v1>"

mgr_app_image_repository = "<as in v1>"
mgr_app_image_tag        = "<as in v1 or newer>"

enable_waf         = false               # keep v1 write behaviour; true adds the WAF and the write header
ingress_group_name = "<v1 group, e.g. rancher>" # to stay on the same ALB; leave the default for a dedicated ALB
```

Variables such as `rancher_cluster_id`, `dlm_execution_role_arn`, `certificate_arn`, `ingress_extra_annotations` and
`tags` keep their meaning. Move server settings from `postgres_extra_helm_values` to `postgres_parameters`.

If the v2 ALB group is shared with other ingresses, keep `ssl_policy` the same as theirs: the ALB listener settings
apply to the whole group.

## 3. Dump the database

Stop mgr-applications so that nothing writes during the dump, then dump the application database to a local file:

```bash
kubectl scale deployment -n <namespace> -l app.kubernetes.io/name=mgr-applications --replicas=0
kubectl exec -n <namespace> postgres-postgresql-0 -- sh -c \
  'PGPASSWORD="$(cat /opt/bitnami/postgresql/secrets/postgres-password)" pg_dump -U postgres -d far_db -Fc' \
  > far_db.dump
pg_restore --list far_db.dump | head
```

The dump holds the application data only, no roles or passwords. Keep it until step 7.

## 4. Release the volume from v1

In the v1 directory, take the volume out of the v1 state, then destroy the rest:

```bash
terraform state rm module.far_postgres_helm.aws_ebs_volume.postgres
terraform destroy
```

The destroy removes the Helm releases, the PersistentVolume (its `Retain` policy leaves the EBS volume alone), the
claim, the StorageClass, the namespace and project, the DLM policy and the v1 credentials store; the EBS volume and its
snapshots stay. If the credentials store is protected from destroy, take it out of the state as well and delete it after
the migration.

## 5. Apply v2

In the v2 directory:

```bash
terraform init
terraform apply -var-file=<v2 tfvars>
```

The apply creates a new volume; on its first start PostgreSQL initializes it and creates `far_admin` and `far_db` with
the passwords from the new credentials store. mgr-applications starts on the empty database and creates its schema.

## 6. Restore the data

Stop mgr-applications, recreate the empty database and restore the dump into it:

```bash
NS=<namespace>
kubectl scale deployment -n "$NS" -l app.kubernetes.io/name=mgr-applications --replicas=0
kubectl exec -n "$NS" postgres-postgresql-0 -c postgresql -- \
  psql -v ON_ERROR_STOP=1 -U postgres -c 'DROP DATABASE far_db' -c 'CREATE DATABASE far_db OWNER far_admin'
kubectl exec -i -n "$NS" postgres-postgresql-0 -c postgresql -- \
  pg_restore -U postgres -d far_db --no-owner --no-acl --role=far_admin --single-transaction --exit-on-error \
  < far_db.dump
kubectl exec -n "$NS" postgres-postgresql-0 -c postgresql -- psql -U postgres -d far_db -c 'ANALYZE'
kubectl scale deployment -n "$NS" -l app.kubernetes.io/name=mgr-applications --replicas=1
```

## 7. Verify and clean up

1. Verify:
   - `curl -s https://<fqdn>/admin/health` is `UP`, and `GET /applications?limit=1` returns the same `totalRecords` as
     before the migration;
   - with `enable_waf = true`, writes need the write header; hand its value over to the clients, see
     [README](./README.md#write-protection).
2. Delete the dump.
3. After the first DLM snapshot of the new volume, delete the v1 volume from step 1. Until then it is the rollback
   point: v1 can be applied again with that volume imported.
