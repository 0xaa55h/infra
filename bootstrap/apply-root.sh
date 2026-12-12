#!/usr/bin/env bash
# Apply the root Application (bootstrap/root.yaml), optionally with an environment values file that is
# not in git (e.g. values.prod.yaml on the server). Its content is embedded as spec.source.helm.values,
# which Argo CD merges over the repo's values.yaml: maps merge per key, lists are replaced whole.
#
# Usage: [VALUES_FILE=values.prod.yaml] bootstrap/apply-root.sh
# Called by install.sh; run it alone after editing the values file. Without VALUES_FILE the embedded
# values are removed again (kubectl apply drops fields it set before).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ -z "${VALUES_FILE:-}" ]]; then
  kubectl apply -f "$ROOT/bootstrap/root.yaml"
  exit 0
fi

[[ -f "$VALUES_FILE" ]] || { echo "VALUES_FILE '$VALUES_FILE' not found. aborting." >&2; exit 1; }
grep -q '^    path: \.$' "$ROOT/bootstrap/root.yaml" \
  || { echo "bootstrap/root.yaml: no '    path: .' line to attach helm values to. aborting." >&2; exit 1; }

# Insert `helm.values: |` (the file, indented) right after spec.source.path. A YAML block string needs no
# yq/jq on the server, and Argo CD validates it when rendering the root chart.
awk -v vf="$VALUES_FILE" '
  { print }
  /^    path: \.$/ {
    print "    helm:"
    print "      values: |"
    while ((getline line < vf) > 0) print (line == "" ? "" : "        " line)
    close(vf)
  }
' "$ROOT/bootstrap/root.yaml" | kubectl apply -f -
