#!/usr/bin/env bash
# Lint + render the root chart, check every generated Argo CD Application is complete,
# then schema-validate the result.
set -euo pipefail
# shellcheck source=ci/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

echo "==> helm lint (root)"
helm lint .

out="$(mktemp --suffix=.yaml)"
trap 'rm -f "$out"' EXIT
helm template infra . >"$out"

echo "==> Application completeness"
# helm lint can't see this: a values.yaml key typo (e.g. chartName instead of chart) renders as
# an empty field, which only fails once Argo CD tries to sync.
broken="$(yq ea '[
  select(.kind == "Application")
  | select(
      ((.spec.destination.namespace // "") == "")
      or (.spec.source and (
        ((.spec.source.repoURL // "") == "")
        or ((.spec.source.targetRevision // "") == "")
        or ((.spec.source.path // "") == "")))
      or (.spec.sources and ([.spec.sources[] | select(
        ((.repoURL // "") == "")
        or ((.targetRevision // "") == "")
        or (((.ref // "") == "") and ((.chart // "") == "") and ((.path // "") == "")))] | length > 0))
    )
  | .metadata.name
] | .[]' "$out")"
if [[ -n "$broken" ]]; then
  echo "Applications with empty repoURL/chart/targetRevision/path/namespace:" >&2
  while read -r app; do echo "  - $app"; done <<<"$broken" >&2
  echo "Check the matching entries under .services in values.yaml." >&2
  exit 1
fi
echo "all Applications complete"

echo "==> kubeconform (root)"
kc "$out"
