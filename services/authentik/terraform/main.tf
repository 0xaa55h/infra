terraform {
  required_version = ">= 1.6"

  required_providers {
    authentik = {
      source  = "goauthentik/authentik"
      version = "2026.11.0"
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

locals {
  oauth_source_meta = {
    github = { name = "GitHub", client_id = var.github_client_id, client_secret = var.github_client_secret }
    google = { name = "Google", client_id = var.google_client_id, client_secret = var.google_client_secret }
  }
  oauth_sources = { for s in var.oauth_sources : s => local.oauth_source_meta[s] }
}

data "authentik_flow" "default_source_authentication" {
  slug = "default-source-authentication"
}

resource "authentik_source_oauth" "this" {
  for_each = local.oauth_sources

  name                = each.value.name
  slug                = each.key
  provider_type       = each.key
  consumer_key        = each.value.client_id
  consumer_secret     = each.value.client_secret
  authentication_flow = data.authentik_flow.default_source_authentication.id
  user_matching_mode  = "identifier"

  lifecycle {
    precondition {
      condition     = each.value.client_id != "" && each.value.client_secret != ""
      error_message = "OAuth source ${each.key} is enabled but its client id/secret is empty."
    }
  }
}
data "authentik_stage" "default_identification" {
  name = "default-authentication-identification"
}

import {
  to = authentik_stage_identification.default
  id = data.authentik_stage.default_identification.id
}

resource "authentik_stage_identification" "default" {
  name        = "default-authentication-identification"
  user_fields = ["email", "username"]
  sources     = [for s in authentik_source_oauth.this : s.uuid]

  lifecycle {
    prevent_destroy = true
  }
}

data "authentik_flow" "default_authorization" {
  slug = "default-provider-authorization-implicit-consent"
}

data "authentik_flow" "default_invalidation" {
  slug = "default-provider-invalidation-flow"
}

data "authentik_certificate_key_pair" "default" {
  name = "authentik Self-signed Certificate"
}

data "authentik_property_mapping_provider_scope" "oidc" {
  managed_list = [
    "goauthentik.io/providers/oauth2/scope-openid",
    "goauthentik.io/providers/oauth2/scope-email",
    "goauthentik.io/providers/oauth2/scope-profile", # includes the `groups` claim
    "goauthentik.io/providers/oauth2/scope-offline_access",
  ]
}

resource "authentik_provider_oauth2" "kubernetes" {
  name               = "kubernetes"
  client_id          = "kubernetes"
  client_type        = "public"
  authorization_flow = data.authentik_flow.default_authorization.id
  invalidation_flow  = data.authentik_flow.default_invalidation.id
  signing_key        = data.authentik_certificate_key_pair.default.id
  property_mappings  = data.authentik_property_mapping_provider_scope.oidc.ids

  include_claims_in_id_token = true

  allowed_redirect_uris = [
    { matching_mode = "strict", url = "http://localhost:8000" },
    { matching_mode = "strict", url = "http://localhost:18000" },
  ]
}

resource "authentik_application" "kubernetes" {
  name              = "Kubernetes"
  slug              = "kubernetes"
  protocol_provider = authentik_provider_oauth2.kubernetes.id
  meta_description  = "kubectl access via kubelogin"
  meta_hide         = true
}

# ---------------------------------------------------------------------------
# Forward auth (Traefik ForwardAuth -> embedded outpost), domain mode.
# One provider covers every host under cookie_domain: the login round-trip happens on
# external_host and the session cookie is set for the whole domain. Apps opt in by
# attaching the Middleware from lib/authentik-forward-auth to their HTTPRoute.
# ---------------------------------------------------------------------------

resource "authentik_provider_proxy" "forward_auth" {
  name               = "forward-auth"
  mode               = "forward_domain"
  external_host      = var.forward_auth.external_host
  cookie_domain      = var.forward_auth.cookie_domain
  authorization_flow = data.authentik_flow.default_authorization.id
  invalidation_flow  = data.authentik_flow.default_invalidation.id
}

resource "authentik_application" "forward_auth" {
  name              = "Forward auth"
  slug              = "forward-auth"
  protocol_provider = authentik_provider_proxy.forward_auth.id
  meta_description  = "Login gate for apps behind the Traefik authentik middleware"
  meta_hide         = true
}

# Who may pass the forward-auth gate (all protected apps at once). With no bindings authentik lets
# every authenticated user in, so an empty allowed_groups means "any authentik user".
resource "authentik_policy_binding" "forward_auth_group" {
  for_each = { for i, g in var.forward_auth.allowed_groups : g => i }

  target = authentik_application.forward_auth.uuid
  group  = authentik_group.this[each.key].id
  order  = each.value
}

# The embedded outpost is created by authentik itself; adopt it to attach the provider.
data "authentik_outpost" "embedded" {
  name = "authentik Embedded Outpost"
}

import {
  to = authentik_outpost.embedded
  id = data.authentik_outpost.embedded.id
}

resource "authentik_outpost" "embedded" {
  name               = "authentik Embedded Outpost"
  type               = "proxy"
  protocol_providers = [authentik_provider_proxy.forward_auth.id]
  # Unset keys fall back to authentik's defaults. authentik_host must be the public URL,
  # otherwise the embedded outpost redirects browsers to its internal address.
  config = jsonencode({
    authentik_host = var.forward_auth.external_host
    log_level      = "info"
  })

  lifecycle {
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Argo CD SSO. Public client + PKCE (enablePKCEAuthentication in argocd-cm), so no client secret
# exists anywhere; the localhost redirect is `argocd login --sso` (default --sso-port 8085).
# Argo CD maps the `groups` claim to roles in argocd-rbac-cm (root values.yaml sso.argocd).
# ---------------------------------------------------------------------------

resource "authentik_provider_oauth2" "argocd" {
  name               = "argocd"
  client_id          = "argocd"
  client_type        = "public"
  authorization_flow = data.authentik_flow.default_authorization.id
  invalidation_flow  = data.authentik_flow.default_invalidation.id
  signing_key        = data.authentik_certificate_key_pair.default.id
  property_mappings  = data.authentik_property_mapping_provider_scope.oidc.ids

  allowed_redirect_uris = [
    { matching_mode = "strict", url = "${var.argocd_url}/auth/callback" },
    { matching_mode = "strict", url = "${var.argocd_url}/pkce/verify" },
    { matching_mode = "strict", url = "http://localhost:8085/auth/callback" },
  ]
}

resource "authentik_application" "argocd" {
  name              = "Argo CD"
  slug              = "argocd"
  protocol_provider = authentik_provider_oauth2.argocd.id
  meta_launch_url   = var.argocd_url
  meta_description  = "GitOps deployments"
}
