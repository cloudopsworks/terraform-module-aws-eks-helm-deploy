##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

# External Secrets will rely on External Secrets Operator installed in the cluster.
# The access to AWS Secrets Manager is managed through the IAM role associated with the Kubernetes service account.
locals {
  external_secrets_json = flatten([
    for key, secret in local.secrets_map : [
      for ent, value in tomap(jsondecode(data.aws_secretsmanager_secret_version.secret[key].secret_string)) : {
        secretKey = "${lower(secret.filtered_key)}_${lower(ent)}"
        remoteRef = {
          key      = secret.secret_name
          property = ent
        }
      }
    ] if startswith(data.aws_secretsmanager_secret_version.secret[key].secret_string, "{")
  ])
  external_secrets_plain = flatten([
    for key, secret in local.secrets_map : [
      {
        secretKey = secret.filtered_key
        remoteRef = {
          key = secret.secret_name
        }
      }
    ] if !startswith(data.aws_secretsmanager_secret_version.secret[key].secret_string, "{")
  ])
  external_secrets_data          = concat(local.external_secrets_json, local.external_secrets_plain)
  external_secrets_store_enabled = local.external_secrets_enabled && local.external_secrets_create_store && length(local.secrets_path_filter) > 0
  external_secrets_store_role_arn = local.external_secrets_store_iam_role_arn != "" ? local.external_secrets_store_iam_role_arn : (
    length(data.aws_iam_role.external_secrets_store_iam_role) > 0 ? data.aws_iam_role.external_secrets_store_iam_role[0].arn : ""
  )
}

# The aws_iam_role data source only looks up by name; an ARN given in store.iam_role_arn is used as-is.
data "aws_iam_role" "external_secrets_store_iam_role" {
  count = local.external_secrets_store_enabled && local.external_secrets_store_iam_role_arn == "" && local.external_secrets_store_iam_role_name != "" ? 1 : 0
  name  = local.external_secrets_store_iam_role_name
}

resource "kubernetes_manifest" "external_secret_store" {
  count = local.external_secrets_store_enabled ? 1 : 0
  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "SecretStore"
    metadata = {
      name      = "${var.release.name}-external-secret-store"
      namespace = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata.0.name : data.kubernetes_namespace_v1.this[0].metadata.0.name
    }
    spec = {
      provider = {
        aws = merge({
          region  = data.aws_region.current.region
          service = "SecretsManager"
          },
          local.external_secrets_store_role_arn != "" ? {
            role = local.external_secrets_store_role_arn
          } : {},
          local.external_secrets_store_sa_auth != "" ? {
            auth = {
              jwt = {
                serviceAccountRef = {
                  name = local.external_secrets_store_sa_auth
                }
              }
            }
          } : {}
        )
      }
    }
  }
}

resource "kubernetes_manifest" "external_secret" {
  count = local.external_secrets_enabled && length(local.secrets_path_filter) > 0 ? 1 : 0
  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "${var.release.name}-external-secret"
      namespace = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata.0.name : data.kubernetes_namespace_v1.this[0].metadata.0.name
    }
    spec = {
      refreshPolicy   = try(var.secrets.external_secrets.on_change, false) ? "OnChange" : "Periodic"
      refreshInterval = try(var.secrets.external_secrets.refresh_interval, "1h")
      secretStoreRef = {
        kind = "SecretStore"
        name = local.external_secrets_create_store ? kubernetes_manifest.external_secret_store[0].object.metadata.name : var.secrets.external_secrets.store_name
      }
      target = {
        name           = "${var.release.name}-external-secret"
        creationPolicy = "Owner"
        deletionPolicy = "Retain"
      }
      data = local.external_secrets_data
    }
  }
}