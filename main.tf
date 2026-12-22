##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

locals {
  secrets_path_filter                  = try(var.secrets.secrets_path_filter, [])
  external_secrets_enabled             = try(var.secrets.external_secrets.enabled, false)
  external_secrets_create_store        = try(var.secrets.external_secrets.create_store, false)
  external_secrets_expand_secrets      = try(var.secret_files.expand_secrets, false)
  external_secrets_store_iam_role_name = try(var.secrets.external_secrets.store.iam_role_name, "")        # Optional: looked up to an ARN; ignored when iam_role_arn is set
  external_secrets_store_iam_role_arn  = try(var.secrets.external_secrets.store.iam_role_arn, "")         # Optional: role the SecretStore assumes; takes precedence over iam_role_name
  external_secrets_store_sa_auth       = try(var.secrets.external_secrets.store.auth_service_account, "") # Optional: service account whose IRSA token authenticates the SecretStore
  secrets_overrides = length(local.secrets_path_filter) > 0 ? (local.external_secrets_enabled ? {
    "injectEnvFrom[0].secretRef.name" = kubernetes_manifest.external_secret[0].object.metadata.name
    } : {
    "injectEnvFrom[0].secretRef.name" = kubernetes_secret.secrets[0].metadata[0].name
    }
  ) : {}
  all_overrides   = merge(var.values_overrides, local.secrets_overrides, local.mount_overrides, local.secret_mount_overrides)
  source_version  = try(var.release.source.version, "")
  app_version     = try(var.release.version, "")
  release_version = coalesce(local.source_version, local.app_version, "NA")
}

resource "kubernetes_namespace_v1" "this" {
  count = var.create_namespace ? 1 : 0
  metadata {
    name = var.namespace
  }
  lifecycle {
    ignore_changes = [
      metadata[0].annotations,
      metadata[0].labels
    ]
  }
}

resource "kubernetes_labels" "this" {
  count       = var.create_namespace ? 1 : 0
  api_version = "v1"
  kind        = "Namespace"
  force       = true
  metadata {
    name = kubernetes_namespace_v1.this[count.index].metadata[0].name
  }
  labels = {
    "app.kubernetes.io/name"       = var.release.name
    "app.kubernetes.io/version"    = replace(local.release_version, "+", "_")
    "app.kubernetes.io/managed-by" = "Terraform"
  }
}

resource "kubernetes_annotations" "this" {
  count       = var.create_namespace ? 1 : 0
  api_version = "v1"
  kind        = "Namespace"
  force       = true
  metadata {
    name = kubernetes_namespace_v1.this[count.index].metadata[0].name
  }
  annotations = var.namespace_annotations
}


data "kubernetes_namespace_v1" "this" {
  count = var.create_namespace ? 0 : 1
  metadata {
    name = var.namespace
  }
}

resource "helm_release" "repo" {
  count            = var.helm_repo_url != "" ? 1 : 0
  name             = var.release.name
  chart            = var.helm_chart_name
  repository       = var.helm_repo_url
  namespace        = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata.0.name : data.kubernetes_namespace_v1.this[0].metadata.0.name
  create_namespace = var.create_namespace
  version          = startswith(var.helm_repo_url, "oci") || local.release_version == "NA" ? null : local.release_version
  wait             = true
  timeout          = var.timeout

  values = [
    file("${var.absolute_path}/${var.values_file}")
  ]

  set = [
    for key, value in local.all_overrides : {
      name  = key
      value = replace(value, ",", "\\,")
      type  = "string"
    }
  ]

  #   dynamic "set_sensitive" {
  #     for_each = var.sensitive_vars
  #
  #     content {
  #       name  = set_sensitive.key
  #       value = replace(set_sensitive.value, ",", "\\,")
  #       type  = "string"
  #     }
  #   }
}

resource "helm_release" "default" {
  count            = var.helm_repo_url == "" ? 1 : 0
  name             = var.release.name
  chart            = var.helm_chart_path == "" ? "${var.absolute_path}/helm/charts" : var.helm_chart_path
  namespace        = var.create_namespace ? kubernetes_namespace_v1.this[0].metadata.0.name : data.kubernetes_namespace_v1.this[0].metadata.0.name
  create_namespace = var.create_namespace
  wait             = true
  timeout          = var.timeout

  values = [
    file(var.values_file)
  ]

  set = [
    for key, value in local.all_overrides : {
      name  = key
      value = replace(value, ",", "\\,")
      type  = "string"
    }
  ]

  # dynamic "set" {
  #   for_each = local.observability_envs
  #   content {
  #     name  = "observability.envs.${set.key}"
  #     value = set.value
  #     type  = "string"
  #   }
  # }

  #   dynamic "set_sensitive" {
  #     for_each = var.sensitive_vars
  #
  #     content {
  #       name  = set_sensitive.key
  #       value = replace(set_sensitive.value, ",", "\\,")
  #       type  = "string"
  #     }
  #   }
}