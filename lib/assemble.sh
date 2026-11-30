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
#   assemble_compose <core_root> <org_root> <env> [<out_file>]
#                     writes compose.generated.yaml (or <out_file>) and
#                     prints its path.
#   ensure_env_compose <core_root> <org_root> <env>
#                     prints compose.yaml if the environment has one,
#                     otherwise assembles and prints compose.generated.yaml.
#   compose_env_files <core_root> <org_root>
#                     the env files to render a compose file with dummy
#                     values, one path per line.
#   check_org <core_root> <org_root> [env...]
#                     `quarantine check`: checks the org's files against
#                     this core. 0 = fine (maybe with warn: lines), 1 = error.

# _assemble_quote <string> — a double-quoted YAML string.
_assemble_quote() { printf '"%s"' "$(_json_escape_string "$1")"; }

# _assemble_in <word> <list...> — true if <word> is one of the list.
_assemble_in() {
  local want="$1" item; shift
  for item in "$@"; do [[ "$item" == "$want" ]] && return 0; done
  return 1
}

# _assemble_app_file <core_root> <org_root> <catalog> <app> — the app's
# compose file. Paths in catalog.yaml are relative to the core folder, paths
# in catalog.org.yaml to the org folder. Fails when no catalog lists it.
_assemble_app_file() {
  local core_root="$1" org_root="$2" catalog="$3" app="$4"
  local org_catalog path base="$1" in_org
  org_catalog="$(catalog_org_path "$org_root")"
  path="$(APP="$app" yq '.apps[] | select(.name == strenv(APP)) | .compose_path' "$catalog")" || return 1
  [[ -n "$path" && "$path" != "null" ]] || return 1
  if [[ -f "$org_catalog" ]]; then
    in_org="$(APP="$app" yq '[(.apps // [])[] | select(.name == strenv(APP))] | length' "$org_catalog")"
    [[ "$in_org" == "0" ]] || base="$org_root"
  fi
  printf '%s\n' "${base}/${path}"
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
  local out="${4:-${env_dir}/compose.generated.yaml}"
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

  # Apps: each manifest app's compose file.
  local catalog app_list all_apps
  catalog="$(catalog_file "$core_root" "$org_root")" || exit 1
  all_apps="$(yq '.apps[].name' "$catalog")" || die "failed to read the catalog — check for syntax errors"
  app_list="$(yq '(.apps // [])[].name' "$manifest")" || die "failed to read ${manifest} — check for syntax errors"
  local -a app_names=() app_files=()
  local app file
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    file="$(_assemble_app_file "$core_root" "$org_root" "$catalog" "$app")" \
      || die "app '${app}' in ${manifest} is not in catalog.yaml or catalog.org.yaml"
    [[ -f "$file" ]] || die "compose file for app '${app}' not found: ${file}"
    app_names+=("$app")
    app_files+=("$file")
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

# ---------------------------------------------------------------------------
# quarantine check
# ---------------------------------------------------------------------------

compose_env_files() {
  local core_root="$1" org_root="$2"
  # The core's defaults first, then dummy values: the core's, then the
  # organization's own when it has them. A later file wins.
  printf '%s\n' "${core_root}/defaults.env" "${core_root}/tests/fixtures/ci.env"
  if [[ -f "${org_root}/extensions/tests/ci.env" ]]; then
    printf '%s\n' "${org_root}/extensions/tests/ci.env"
  fi
}

# The keys generate_env_file (bin/quarantine) always writes. settings.env
# may not set them. tests/test_check.sh checks this list against it.
CHECK_FIXED_PLATFORM_KEYS=(
  DOMAIN QUARANTINE_ENV ACME_EMAIL CF_DNS_API_TOKEN POSTGRES_ADMIN_PASSWORD
  ZITADEL_MASTERKEY ZITADEL_ADMIN_PASSWORD ZITADEL_DATABASE_POSTGRES_DSN
  ZITADEL_PROJECT_ID OAUTH2_PROXY_COOKIE_SECRET GH_RUNNER_PAT RUNNER_LABELS
  TRAEFIK_TRACING
)

# _check_platform_keys <catalog> <manifest> — every key `quarantine start`
# writes into .env itself, one per line: the fixed ones, then the ones the
# catalog and the manifest add (OIDC, buckets, generated secrets, versions).
_check_platform_keys() {
  local catalog="$1" manifest="$2" app var
  printf '%s\n' "${CHECK_FIXED_PLATFORM_KEYS[@]}"
  local oidc bucket
  oidc="$(yq '.apps[] | select(.needs_oidc == true) | .name' "$catalog")" || die "failed to read the catalog"
  bucket="$(yq '.apps[] | select(.needs_bucket == true) | .name' "$catalog")" || die "failed to read the catalog"
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    var="$(printf '%s' "$app" | tr '[:lower:]-' '[:upper:]_')"
    printf '%s\n' "OIDC_CLIENT_ID_${var}" "OIDC_CLIENT_SECRET_${var}" "ZITADEL_PROJECT_ID_${var}"
  done <<< "$oidc"
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    var="$(printf '%s' "$app" | tr '[:lower:]-' '[:upper:]_')"
    printf '%s\n' "S3_BUCKET_${var}" "S3_ACCESS_KEY_ID_${var}" "S3_SECRET_ACCESS_KEY_${var}"
  done <<< "$bucket"
  [[ -f "$manifest" ]] || return 0
  # Generated secrets of the manifest's apps, and the version of each app
  # the manifest pins.
  local apps pinned
  apps="$(yq '(.apps // [])[].name' "$manifest")" || die "failed to read ${manifest}"
  pinned="$(yq '(.apps // [])[] | select(.version != null) | .name' "$manifest")" || die "failed to read ${manifest}"
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    APP="$app" yq '.apps[] | select(.name == strenv(APP)) | (.generated_secrets // [])[] | .env' "$catalog" \
      || die "failed to read the catalog"
  done <<< "$apps"
  while IFS= read -r app; do
    [[ -n "$app" ]] && printf '%s_VERSION\n' "$(printf '%s' "$app" | tr '[:lower:]-' '[:upper:]_')"
  done <<< "$pinned"
  return 0
}

# _check_quarantine_yaml <core_root> <org_root> — the org's quarantine.yaml
# must be a schema this core reads. No file means schema 1.
_check_quarantine_yaml() {
  local core_root="$1" file="${2}/quarantine.yaml" schema version
  [[ -f "$file" ]] || return 0
  schema="$(yq '.schema // 1' "$file")" || die "quarantine.yaml is not valid YAML"
  version="$(tr -d '[:space:]' < "${core_root}/VERSION" 2>/dev/null || true)"
  [[ "$schema" == "1" ]] || die "quarantine.yaml: schema ${schema} is not supported by core ${version:-(no VERSION file)}"
}

# _check_overrides <core_root> <org_root> <env> — every service an
# overrides/<name>.yaml sets should exist in <name>'s own compose file.
# One that does not is most likely a typo: a warning, not an error.
_check_overrides() {
  local core_root="$1" org_root="$2" env="$3"
  local dir="${org_root}/environments/${env}/overrides"
  [[ -d "$dir" ]] || return 0
  local catalog f name target line svc ours theirs
  catalog="$(catalog_file "$core_root" "$org_root")" || exit 1
  for f in "$dir"/*.yaml; do
    [[ -e "$f" ]] || continue
    name="$(basename "$f" .yaml)"
    ours="$(yq '[(.services // {}) | keys | .[]] | join(" ")' "$f" 2>/dev/null)" \
      || die "environments/${env}/overrides/${name}.yaml is not valid YAML"
    target=""
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"; line="${line//[[:space:]]/}"
      [[ -n "$line" && "$(basename "$(dirname "$line")")" == "$name" ]] && target="${core_root}/${line}"
    done < "${core_root}/infra/components.txt"
    [[ -n "$target" ]] || target="$(_assemble_app_file "$core_root" "$org_root" "$catalog" "$name")" || continue
    theirs="$(yq '[(.services // {}) | keys | .[]] | join(" ")' "$target")" || die "failed to read ${target}"
    for svc in $ours; do
      [[ " $theirs " == *" $svc "* ]] \
        || printf 'warn: %s: overrides/%s.yaml sets service %s, which %s does not have (typo?)\n' \
             "$env" "$name" "$svc" "${target#"${core_root}"/}"
    done
  done
}

# _check_env <core_root> <org_root> <env> <tmp_dir> — one environment.
# Dies on the first error; run it in a subshell.
_check_env() {
  local core_root="$1" org_root="$2" env="$3" tmp="$4"
  local env_dir="${org_root}/environments/${env}"
  [[ -d "$env_dir" ]] || die "no environment '${env}': ${env_dir} does not exist"

  # settings.env, with the same rule `quarantine start` uses, against
  # dummy values for every key the platform writes.
  local catalog keys key target="${tmp}/${env}.env"
  catalog="$(catalog_file "$core_root" "$org_root")" || exit 1
  keys="$(_check_platform_keys "$catalog" "${env_dir}/manifest.yaml")" || exit 1
  : > "$target"
  envfile_defaults "${core_root}/defaults.env" "$target"
  for key in $keys; do printf '%s=dummy\n' "$key" >> "$target"; done
  envfile_append "${env_dir}/settings.env" "$target" "environments/${env}/settings.env" "${core_root}/defaults.env"

  # The compose file: compose.yaml as it is, or assembled into the temp
  # folder (the org's own compose.generated.yaml is left alone).
  local compose
  if [[ -f "${env_dir}/compose.yaml" ]]; then
    compose="${env_dir}/compose.yaml"
    [[ ! -d "${env_dir}/overrides" ]] \
      || printf 'warn: %s: overrides/ is not used, because this environment has its own compose.yaml\n' "$env"
  else
    compose="$(assemble_compose "$core_root" "$org_root" "$env" "${tmp}/${env}.compose.yaml")" || exit 1
    _check_overrides "$core_root" "$org_root" "$env"
  fi

  # Render it with dummy values, as CI does, plus the org's settings.env.
  local -a args=()
  local f out
  while IFS= read -r f; do args+=(--env-file "$f"); done < <(compose_env_files "$core_root" "$org_root")
  [[ -f "${env_dir}/settings.env" ]] && args+=(--env-file "${env_dir}/settings.env")
  out="$(docker compose -p "quarantine-${env}" "${args[@]}" --profile '*' -f "$compose" config --quiet 2>&1)" \
    || die "environments/${env}: docker compose config failed:"$'\n'"${out}"
  printf 'ok: %s\n' "$env"
}

check_org() {
  local core_root="$1" org_root="$2"; shift 2
  local -a envs=("$@")
  local failed=0 env d tmp

  [[ -d "${org_root}/environments" ]] || die "no environments/ folder in ${org_root}"
  if (( ${#envs[@]} == 0 )); then
    for d in "${org_root}/environments"/*/; do
      env="$(basename "$d")"
      [[ "$env" == "_template" ]] || envs+=("$env")
    done
  fi
  (( ${#envs[@]} > 0 )) || die "no environments to check in ${org_root}/environments"

  ( _check_quarantine_yaml "$core_root" "$org_root" ) || failed=1

  tmp="$(mktemp -d "${TMPDIR:-/tmp}/quarantine-check.XXXXXX")" || die "could not create a temp folder"
  trap_add "rm -rf '${tmp}'"
  for env in "${envs[@]}"; do
    ( _check_env "$core_root" "$org_root" "$env" "$tmp" ) || failed=1
  done
  rm -rf "$tmp"

  if (( failed )); then
    printf 'check failed: fix the errors above before you deploy\n'
    return 1
  fi
  printf 'check passed\n'
}
