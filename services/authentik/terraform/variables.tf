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