terraform {
  required_version = ">= 1.6"

  required_providers {
    authentik = {
      source  = "goauthentik/authentik"
      version = "2026.8.3"
    }
  }

  backend "kubernetes" {
    secret_suffix     = "authentik-rbac"
    namespace         = "authentik"
    in_cluster_config = true
  }
}

provider "authentik" {
  url   = var.authentik_url
  token = var.authentik_token
}

locals {
  groups = { for g in var.groups : g.name => g }
  users  = { for u in var.users : u.name => u }
}

resource "authentik_group" "this" {
  for_each = local.groups

  name = each.key
  attributes = jsonencode({
    displayName = each.value.displayName
    managedBy   = "infra-rbac"
  })
}

resource "authentik_user" "this" {
  for_each = local.users

  username  = each.key
  name      = each.value.displayName
  email     = each.value.email
  is_active = true
  groups    = [for g in each.value.groups : authentik_group.this[g].id]
  attributes = jsonencode({
    managedBy = "infra-rbac"
  })
}
