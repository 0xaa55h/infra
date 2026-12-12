#!/usr/bin/env bash
# One-time cluster bootstrap. After this, everything is GitOps: push to git, Argo syncs.
#
# Prereq: k3s installed without flannel/traefik (see README), kubeconfig pointing at it.
# Usage:  EXPECTED_CONTEXT=<kube-context> [BWS_ACCESS_TOKEN=<token>] [VALUES_FILE=values.prod.yaml] bootstrap/install.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${EXPECTED_CONTEXT:?set EXPECTED_CONTEXT to the target kube context}"

ctx="$(kubectl config current-context)"
if [[ "$ctx" != "$EXPECTED_CONTEXT" ]]; then
  echo "current context is '$ctx', expected '$EXPECTED_CONTEXT'. aborting." >&2
  exit 1
fi

# Fail before the slow steps, not at step 4 (bootstrap/apply-root.sh).
if [[ -n "${VALUES_FILE:-}" && ! -f "$VALUES_FILE" ]]; then
  echo "VALUES_FILE '$VALUES_FILE' not found. aborting." >&2
  exit 1
fi

# Ask up front rather than after the slow steps; consumed by bitwarden-token.sh (step 3).
if [[ -z "${BWS_ACCESS_TOKEN:-}" ]]; then
  read -rsp "Bitwarden machine account access token: " BWS_ACCESS_TOKEN
  echo
fi
export BWS_ACCESS_TOKEN

# argo-cd chart version from values.yaml (services.argocd.version)
ARGOCD_VERSION="$(awk '/^  argocd:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/version:/{print $2;exit}' "$ROOT/values.yaml")"
[[ -n "$ARGOCD_VERSION" ]] || { echo "could not read services.argocd.version from values.yaml" >&2; exit 1; }

# calico version from bootstrap/calico.yaml (tigera-operator HelmChart)
CALICO_VERSION="$(awk '/^  version:/{print $2;exit}' "$ROOT/bootstrap/calico.yaml")"
[[ -n "$CALICO_VERSION" ]] || { echo "could not read version from bootstrap/calico.yaml" >&2; exit 1; }

echo "==> 1/4 Calico $CALICO_VERSION (CNI)"
# CRDs outside Helm: too big for a Helm release Secret (1MiB limit)
helm template calico-crds crd.projectcalico.org.v1 \
  --repo https://docs.tigera.io/calico/charts --version "$CALICO_VERSION" \
  | kubectl apply --server-side --force-conflicts -f -
kubectl apply -f "$ROOT/bootstrap/calico.yaml"
kubectl wait node --all --for=condition=Ready --timeout=10m

echo "==> 2/4 Argo CD $ARGOCD_VERSION"
values_args=()
[[ -f "$ROOT/services/argocd/values.yaml" ]] && values_args=(-f "$ROOT/services/argocd/values.yaml")
helm upgrade --install argocd argo-cd \
  --repo https://argoproj.github.io/argo-helm \
  --version "$ARGOCD_VERSION" \
  --namespace argocd --create-namespace \
  "${values_args[@]}" \
  --wait --timeout 10m

echo "==> 3/4 Bitwarden access token"
"$ROOT/bootstrap/bitwarden-token.sh"

echo "==> 4/4 root Application${VALUES_FILE:+ (values: $VALUES_FILE)}"
"$ROOT/bootstrap/apply-root.sh"

echo
echo "done. admin password:"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
