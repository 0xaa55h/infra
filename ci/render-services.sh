#!/usr/bin/env bash
# Render every service in values.yaml the way Argo CD would (upstream chart + services/<name>/values.yaml
# + merged global values) and schema-validate the output. Catches values typos and breaking chart bumps.
#
# Usage: ci/render-services.sh [service...]   (default: all enabled services)
set -euo pipefail
# shellcheck source=ci/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The root chart builds each Application's valuesObject (merged global + tpl'd helmValues); reuse it as is.
helm template infra . >"$work/root.yaml"

self_repo="$(yq '.repoURL' values.yaml)"

if [[ $# -gt 0 ]]; then
  names=("$@")
else
  mapfile -t names < <(yq '.services | keys | .[]' values.yaml)
fi

failed=()
for name in "${names[@]}"; do
  get() { yq ".services.\"$name\".$1 // \"\"" values.yaml; }

  if [[ "$(yq ".services.\"$name\" | has(\"enabled\") and .enabled == false" values.yaml)" == "true" ]]; then
    echo "==> $name: disabled, skipping"
    continue
  fi

  path="$(get path)"
  repo="$(get repoURL)"
  version="$(get version)"
  ns="$(get namespace)"
  manifest="$work/$name.yaml"
  # Argo CD passes valuesObject as an extra values file (deep-merged), not --set (which would replace .global).
  global_values="$work/$name-global.yaml"
  NAME="$name" yq 'select(.kind == "Application" and .metadata.name == strenv(NAME))
      | (.spec.sources[0].helm.valuesObject // {})' "$work/root.yaml" >"$global_values"
  # Repo-local charts additionally get the root keys listed in `inject` (mirrors templates/applications.yaml).
  local_values="$work/$name-local.yaml"
  yq ". as \$root | {\"global\": ((.global // {}) * (.services.\"$name\".global // {}))}
      * ((.services.\"$name\".inject // []) | map({(.): (\$root[.] // {})}) | .[] as \$i ireduce ({}; . * \$i))" \
    values.yaml >"$local_values"

  echo "==> $name"
  # Not `if ! ( ... )`: bash ignores set -e inside a subshell used as a condition.
  set +e
  (
    set -e
    if [[ -n "$path" ]]; then
      if [[ -z "$repo" || "$repo" == "$self_repo" ]]; then
        src="$path"
      else
        echo "    git $repo@$version:$path"
        git clone -q --depth 1 --branch "$version" "$repo" "$work/$name-src" 2>/dev/null
        src="$work/$name-src/$path"
      fi
      if [[ "$(get helmPath)" == "true" ]]; then
        helm template "$name" "$src" -n "$ns" -f "$local_values" >"$manifest"
      else
        manifest="$src"  # plain directory: kubeconform walks it recursively
      fi
    else
      chart="$(get chart)"
      helm_repo="$(get helmRepo)"
      values_dir="$(get values)"
      values_file="${values_dir:-services}/$name/values.yaml"
      values_args=()
      [[ -f "$values_file" ]] && values_args=(-f "$values_file")
      echo "    helm $helm_repo $chart@$version ${values_args[*]:-}"
      helm template "$name" "$chart" --repo "$helm_repo" --version "$version" \
        -n "$ns" "${values_args[@]}" -f "$global_values" >"$manifest"
      if [[ "$(get localChart)" == "true" ]]; then
        echo "    local ${values_dir:-services}/$name"
        helm template "$name-local" "${values_dir:-services}/$name" -n "$ns" -f "$local_values" >>"$manifest"
      fi
      if [[ "$(get forwardAuth)" == "true" ]]; then
        echo "    local lib/authentik-forward-auth"
        echo "---" >>"$manifest"
        helm template "$name" lib/authentik-forward-auth -n "$ns" >>"$manifest"
      fi
    fi
    kc "$manifest"
  )
  rc=$?
  set -e
  [[ $rc -eq 0 ]] || failed+=("$name")
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo >&2
  echo "failed: ${failed[*]}" >&2
  exit 1
fi
