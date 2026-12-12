# Authentik users & groups from the root values.yaml `rbac` object.
# Run by the PostSync Job in ../templates/terraform.yaml; inputs arrive as terraform.tfvars.json.
# State lives in Secret authentik/tfstate-default-authentik-rbac, so removing a user or group from
# values deletes it from Authentik on the next sync.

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

variable "authentik_url" {
  type = string
}

variable "authentik_token" {
  type      = string
  sensitive = true
}

variable "groups" {
  type = list(object({
    name        = string
    displayName = string
  }))
  default = []
}

variable "users" {
  type = list(object({
    name        = string
    displayName = string
    email       = optional(string)
    groups      = list(string)
  }))
  default = []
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
