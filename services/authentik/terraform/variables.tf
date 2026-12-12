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

variable "oauth_sources" {
  description = "Enabled login sources (subset of github, google)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.oauth_sources : contains(["github", "google"], s)])
    error_message = "oauth_sources may only contain \"github\" and \"google\"."
  }
}

variable "github_client_id" {
  type    = string
  default = ""
}

variable "github_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "google_client_id" {
  type    = string
  default = ""
}

variable "google_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "forward_auth" {
  description = "Domain-mode forward auth: public authentik URL and the cookie domain it covers."
  type = object({
    external_host  = string
    cookie_domain  = string
    allowed_groups = optional(list(string), [])
  })
}

variable "argocd_url" {
  description = "Public Argo CD URL (no trailing slash), used for the OIDC redirect URIs."
  type        = string
}
