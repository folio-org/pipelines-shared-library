data "aws_eks_cluster" "this" {
  name = var.cluster_name
}

data "aws_subnet" "this" {
  id = tolist(data.aws_eks_cluster.this.vpc_config[0].subnet_ids)[0]
}

locals {
  postgres_labels = {
    "app.kubernetes.io/name"       = "postgresql"
    "app.kubernetes.io/instance"   = var.namespace_name
    "app.kubernetes.io/component"  = "primary"
    "app.kubernetes.io/managed-by" = "terraform"
  }
  postgres_selector = {
    "app.kubernetes.io/name"      = "postgresql"
    "app.kubernetes.io/instance"  = var.namespace_name
    "app.kubernetes.io/component" = "primary"
  }
  postgres_image = format(
    "%s/%s:%s%s",
    var.image_registry,
    var.image_repository,
    var.image_tag,
    var.image_digest == "" ? "" : "@${var.image_digest}"
  )
  postgres_parameters = merge({
    max_connections              = tostring(var.db_max_connections)
    shared_buffers               = "512MB"
    effective_cache_size         = "1024MB"
    maintenance_work_mem         = "128MB"
    checkpoint_completion_target = "0.9"
    wal_buffers                  = "16MB"
    min_wal_size                 = "80MB"
    max_wal_size                 = "1GB"
    default_statistics_target    = "100"
    random_page_cost             = "1.1"
    effective_io_concurrency     = "200"
    work_mem                     = "3096kB"
    log_connections              = "on"
    log_disconnections           = "on"
    log_statement                = "ddl"
  }, var.postgres_parameters)
  secrets_dir = "/run/secrets/postgres"
}

resource "kubernetes_config_map_v1" "initdb" {
  metadata {
    name      = "${var.namespace_name}-postgres-initdb"
    namespace = var.namespace_name
    labels    = local.postgres_labels
  }

  data = {
    "10-application-database.sh" = <<-EOT
      #!/bin/bash
      set -euo pipefail
      psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<'EOSQL'
      \getenv db_user DB_USERNAME
      \getenv db_name DB_NAME
      \set db_password `cat ${local.secrets_dir}/password`
      CREATE ROLE :"db_user" LOGIN PASSWORD :'db_password';
      CREATE DATABASE :"db_name" OWNER :"db_user";
      EOSQL
    EOT
  }
}

resource "kubernetes_service_v1" "postgres" {
  metadata {
    name      = local.postgresql_service_name
    namespace = var.namespace_name
    labels    = local.postgres_labels
  }

  spec {
    type     = "ClusterIP"
    selector = local.postgres_selector
    port {
      name        = "tcp-postgresql"
      port        = var.db_port
      target_port = "tcp-postgresql"
    }
  }
}

resource "kubernetes_service_v1" "postgres_headless" {
  metadata {
    name      = "${local.postgresql_service_name}-hl"
    namespace = var.namespace_name
    labels    = local.postgres_labels
  }

  spec {
    type                        = "ClusterIP"
    cluster_ip                  = "None"
    publish_not_ready_addresses = true
    selector                    = local.postgres_selector
    port {
      name        = "tcp-postgresql"
      port        = var.db_port
      target_port = "tcp-postgresql"
    }
  }
}

resource "kubernetes_stateful_set_v1" "postgres" {
  metadata {
    name      = local.postgresql_service_name
    namespace = var.namespace_name
    labels    = local.postgres_labels
  }

  spec {
    replicas     = 1
    service_name = kubernetes_service_v1.postgres_headless.metadata[0].name

    selector {
      match_labels = local.postgres_selector
    }

    update_strategy {
      type = "RollingUpdate"
    }

    template {
      metadata {
        labels = local.postgres_labels
      }

      spec {
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 60

        security_context {
          run_as_user            = 999
          run_as_group           = 999
          run_as_non_root        = true
          fs_group               = 999
          fs_group_change_policy = "OnRootMismatch"
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "postgresql"
          image = local.postgres_image
          args  = concat(["postgres"], flatten([for name, value in local.postgres_parameters : ["-c", "${name}=${value}"]]))

          port {
            name           = "tcp-postgresql"
            container_port = var.db_port
          }

          env {
            name  = "PGDATA"
            value = "/var/lib/postgresql/data/pgdata"
          }
          env {
            name  = "POSTGRES_USER"
            value = "postgres"
          }
          env {
            name  = "POSTGRES_PASSWORD_FILE"
            value = "${local.secrets_dir}/postgres-password"
          }
          env {
            name  = "DB_USERNAME"
            value = var.db_username
          }
          env {
            name  = "DB_NAME"
            value = var.db_name
          }

          resources {
            requests = {
              memory = var.memory_request
            }
            limits = {
              memory = var.memory_limit
            }
          }

          startup_probe {
            exec {
              command = ["pg_isready", "--host=127.0.0.1", "--port=${var.db_port}", "--username=postgres"]
            }
            period_seconds    = 10
            failure_threshold = 60
          }

          readiness_probe {
            exec {
              command = ["pg_isready", "--host=127.0.0.1", "--port=${var.db_port}", "--username=postgres"]
            }
            period_seconds    = 10
            failure_threshold = 3
          }

          liveness_probe {
            exec {
              command = ["pg_isready", "--host=127.0.0.1", "--port=${var.db_port}", "--username=postgres"]
            }
            period_seconds    = 15
            timeout_seconds   = 5
            failure_threshold = 6
          }

          lifecycle {
            pre_stop {
              exec {
                command = ["pg_ctl", "stop", "--mode=fast", "--wait"]
              }
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/lib/postgresql/data"
          }
          volume_mount {
            name       = "secrets"
            mount_path = local.secrets_dir
            read_only  = true
          }
          volume_mount {
            name       = "initdb"
            mount_path = "/docker-entrypoint-initdb.d"
            read_only  = true
          }
          volume_mount {
            name       = "run"
            mount_path = "/var/run/postgresql"
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
          volume_mount {
            name       = "shm"
            mount_path = "/dev/shm"
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.postgres.metadata[0].name
          }
        }
        volume {
          name = "secrets"
          secret {
            secret_name  = kubernetes_secret_v1.auth.metadata[0].name
            default_mode = "0440"
          }
        }
        volume {
          name = "initdb"
          config_map {
            name         = kubernetes_config_map_v1.initdb.metadata[0].name
            default_mode = "0555"
          }
        }
        volume {
          name = "run"
          empty_dir {}
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
        volume {
          name = "shm"
          empty_dir {
            medium     = "Memory"
            size_limit = "512Mi"
          }
        }
      }
    }
  }

  wait_for_rollout = true

  timeouts {
    create = "15m"
    update = "15m"
  }
}
