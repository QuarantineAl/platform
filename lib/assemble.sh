# shellcheck shell=bash
# lib/assemble.sh — writes an environment's compose file when it has none.
#
# An environment with its own environments/<env>/compose.yaml uses that file,
# exactly as before. Without one, `quarantine start` writes
# environments/<env>/compose.generated.yaml (git-ignored) from:
#   - infra/components.txt in the core: the infra compose files, in order,
#     minus any named in `disable:` in the org's quarantine.yaml, and minus
#     github-runner unless the manifest has `runner: true`;
#   - then every app in the manifest, in manifest order.
# A file environments/<env>/overrides/<name>.yaml is layered on top of the
# component or app called <name>.
#
# Needs lib/common.sh and lib/catalog.sh sourced first.
#
#   assemble_compose <core_root> <org_root> <env>
#                     writes compose.generated.yaml and prints its path.
#   ensure_env_compose <core_root> <org_root> <env>
#                     prints compose.yaml if the environment has one,
#                     otherwise assembles and prints compose.generated.yaml.

# _assemble_quote <string> — a double-quoted YAML string.
_assemble_quote() { printf '"%s"' "$(_json_escape_string "$1")"; }

# _assemble_in <word> <list...> — true if <word> is one of the list.
_assemble_in() {
  local want="$1" item; shift
  for item in "$@"; do [[ "$item" == "$want" ]] && return 0; done
  return 1
}

# _assemble_entry <overrides_dir> <name> <file> — one include item, as a
# path list when there is an override for <name>.
_assemble_entry() {
  local ov="${1}/${2}.yaml"
  if [[ -f "$ov" ]]; then
    printf '  - path:\n      - %s\n      - %s\n' "$(_assemble_quote "$3")" "$(_assemble_quote "$ov")"
  else
    printf '  - path: %s\n' "$(_assemble_quote "$3")"
  fi
}

assemble_compose() {
  local core_root="$1" org_root="$2" env="$3"
  local env_dir="${org_root}/environments/${env}"
  local manifest="${env_dir}/manifest.yaml"
  local out="${env_dir}/compose.generated.yaml"
  local list="${core_root}/infra/components.txt"
  local settings="${org_root}/quarantine.yaml"
  local overrides="${env_dir}/overrides"

  [[ -f "$manifest" ]] || die "no manifest.yaml for environment '${env}': ${manifest}"
  [[ -f "$list" ]] || die "no component list at ${list}"

  # Infra components: the name is the folder the compose file is in.
  local -a comp_names=() comp_files=()
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line//[[:space:]]/}"
    [[ -z "$line" ]] && continue
    [[ -f "${core_root}/${line}" ]] || die "infra/components.txt lists ${line}, which does not exist"
    comp_names+=("$(basename "$(dirname "$line")")")
    comp_files+=("${core_root}/${line}")
  done < "$list"

  # disable: in the org's quarantine.yaml (optional).
  local -a disabled=()
  if [[ -f "$settings" ]]; then
    local kind names
    kind="$(yq '(.disable // []) | type' "$settings")" || die "failed to read ${settings} — check for syntax errors"
    [[ "$kind" == "!!seq" ]] || die "'disable' in ${settings} must be a list"
    names="$(yq '(.disable // [])[]' "$settings")" || die "failed to read ${settings}"
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      _assemble_in "$line" "${comp_names[@]}" \
        || die "disable: '${line}' in ${settings} is not a component (one of: ${comp_names[*]})"
      disabled+=("$line")
    done <<< "$names"
  fi

  local runner
  runner="$(yq '.runner // false' "$manifest")" || die "failed to read ${manifest} — check for syntax errors"

  # Apps: each manifest app's compose file. Paths in catalog.yaml are
  # relative to the core folder, paths in catalog.org.yaml to the org folder.
  local catalog org_catalog app_list all_apps
  catalog="$(catalog_file "$core_root" "$org_root")" || exit 1
  org_catalog="$(catalog_org_path "$org_root")"
  all_apps="$(yq '.apps[].name' "$catalog")" || die "failed to read the catalog — check for syntax errors"
  app_list="$(yq '(.apps // [])[].name' "$manifest")" || die "failed to read ${manifest} — check for syntax errors"
  local -a app_names=() app_files=()
  local app path base in_org
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    path="$(APP="$app" yq '.apps[] | select(.name == strenv(APP)) | .compose_path' "$catalog")"
    [[ -n "$path" && "$path" != "null" ]] \
      || die "app '${app}' in ${manifest} is not in catalog.yaml or catalog.org.yaml"
    base="$core_root"
    if [[ -f "$org_catalog" ]]; then
      in_org="$(APP="$app" yq '[(.apps // [])[] | select(.name == strenv(APP))] | length' "$org_catalog")"
      [[ "$in_org" == "0" ]] || base="$org_root"
    fi
    [[ -f "${base}/${path}" ]] || die "compose file for app '${app}' not found: ${base}/${path}"
    app_names+=("$app")
    app_files+=("${base}/${path}")
  done <<< "$app_list"

  # Every override must name a component or a catalog app.
  local f name
  if [[ -d "$overrides" ]]; then
    for f in "$overrides"/*; do
      [[ -e "$f" ]] || continue
      name="$(basename "$f")"
      [[ "$name" == *.yaml ]] || die "override ${name} must end in .yaml (environments/${env}/overrides/)"
      name="${name%.yaml}"
      # shellcheck disable=SC2086 # one app name per line, no spaces
      _assemble_in "$name" "${comp_names[@]}" $all_apps \
        || die "override ${name}.yaml does not match any component or app (environments/${env}/overrides/)"
    done
  fi

  local tmp
  tmp="$(mktemp "${out}.XXXXXX")" || die "could not create a temp file next to ${out}"
  local i
  if ! {
    printf '# Generated by `quarantine start` (lib/assemble.sh), because this\n'
    printf '# environment has no compose.yaml. Do not edit: it is rewritten on\n'
    printf '# every start. Change a component with overrides/<name>.yaml instead.\n'
    printf 'include:\n'
    for i in "${!comp_names[@]}"; do
      name="${comp_names[$i]}"
      _assemble_in "$name" "${disabled[@]}" && continue
      [[ "$name" == "github-runner" && "$runner" != "true" ]] && continue
      _assemble_entry "$overrides" "$name" "${comp_files[$i]}"
    done
    for i in "${!app_names[@]}"; do
      _assemble_entry "$overrides" "${app_names[$i]}" "${app_files[$i]}"
    done
  } > "$tmp" || ! chmod 644 "$tmp"; then
    rm -f "$tmp"
    die "failed to write ${out}"
  fi
  mv "$tmp" "$out"
  printf '%s\n' "$out"
}

ensure_env_compose() {
  local core_root="$1" org_root="$2" env="$3"
  local handwritten="${org_root}/environments/${env}/compose.yaml"
  if [[ -f "$handwritten" ]]; then
    printf '%s\n' "$handwritten"
    return 0
  fi
  assemble_compose "$core_root" "$org_root" "$env"
}
