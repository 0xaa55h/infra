#!/usr/bin/env bash
# Create/rotate the Bitwarden Secrets Manager machine account access token as Secret
# external-secrets/bw-auth-token (read by ClusterSecretStore `bitwarden`, services/external-secrets).
# This is the one secret that can't come from Bitwarden itself.
#
# Usage: BWS_ACCESS_TOKEN=<token> bootstrap/bitwarden-token.sh   (prompts if unset)
# Called by install.sh; run it alone to rotate the token.
set -euo pipefail

NAMESPACE=external-secrets

if [[ -z "${BWS_ACCESS_TOKEN:-}" ]]; then
  read -rsp "Bitwarden machine account access token: " BWS_ACCESS_TOKEN
  echo
fi
[[ -n "$BWS_ACCESS_TOKEN" ]] || { echo "empty token. aborting." >&2; exit 1; }

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
# Token goes through stdin, never argv (visible in ps).
printf '%s' "$BWS_ACCESS_TOKEN" \
  | kubectl -n "$NAMESPACE" create secret generic bw-auth-token --from-file=token=/dev/stdin \
      --dry-run=client -o yaml \
  | kubectl apply -f -
