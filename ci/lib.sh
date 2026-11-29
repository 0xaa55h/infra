# Shared helpers for CI scripts. Source, don't execute.
# shellcheck shell=bash

# shellcheck disable=SC2034 # used by scripts that source this
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Validate manifests from stdin (or given paths) against Kubernetes + CRD schemas.
# CRDs come from datreeio/CRDs-catalog; kinds with no published schema are skipped (shown in summary).
kc() {
  kubeconform \
    -strict \
    -summary \
    -ignore-missing-schemas \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "$@"
}
