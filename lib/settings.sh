# shellcheck shell=bash
# lib/settings.sh — the settings an app or a part of the platform declares
# (`settings:` in catalog.yaml, catalog.org.yaml and components.yaml; the
# format is described at the top of catalog.yaml). The web panel can change
# these and nothing else.
#
# Needs lib/common.sh, lib/catalog.sh and lib/envfile.sh sourced first, and
# QUARANTINE_CORE, QUARANTINE_REPO and QUARANTINE_ENV set.
#
#   settings_of <app>          the list as JSON, always with every field:
#                              key, manifest (true: a key of manifest.yaml,
#                              not a line of settings.env), title, help, type,
#                              default, min, max, options, restarts.
#   settings_now <app>         the same without the secrets, and with `value`:
#                              what this environment sets, or null.
#   setting_misfit <setting> <value>
#                              prints why the value does not fit, or nothing.
#   settings_check_declared    dies when a declaration is wrong
#                              (`quarantine check`).

settings_of() {
  local app="$1" file="${QUARANTINE_CORE}/components.yaml" list=.components
  if [[ "$(NAME="$app" yq '[.components[] | select(.name == strenv(NAME))] | length' "$file")" == 0 ]]; then
    file="$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")" || return 1
    list=.apps
    [[ "$(NAME="$app" yq '[.apps[] | select(.name == strenv(NAME))] | length' "$file")" != 0 ]] || die "'${app}' is not in the platform's catalog"
  fi
  NAME="$app" DEFAULTS="$(grep -E '^[A-Z][A-Z0-9_]*=' "${QUARANTINE_CORE}/defaults.env")" yq -o json -I0 '
    (strenv(DEFAULTS) | split("\n")) as $defaults
    | ['"$list"'[] | select(.name == strenv(NAME)) | .settings // []] | .[0] | map(. as $s
      | (.env // .manifest // "" | tostring) as $key
      | {"key": $key, "manifest": ($s | has("manifest")), "title": (.title // "" | tostring), "help": (.help // "" | tostring), "type": (.type // "" | tostring),
         "default": ([([$s | select(has("default")) | .default | tostring]), ([$defaults[] | select(sub("=.*", "") == $key) | sub("^[^=]*=", "")]), [""]] | map(.[]) | .[0]),
         "min": (.min // "" | tostring), "max": (.max // "" | tostring), "restarts": (.restarts == true),
         "options": [(.options // [])[] | [select(type == "!!map")][] // {"value": ., "title": .} | {"value": (.value | tostring), "title": (.title // .value | tostring)}]})' "$file"
}

settings_now() {
  local list dir="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}" lines="" switches
  list="$(settings_of "$1")" || return 1
  [[ ! -f "${dir}/settings.env" ]] || lines="$(grep -E '^[A-Z][A-Z0-9_]*=' "${dir}/settings.env")" || true
  switches="$(yq -o json -I0 'with_entries(select(.value | type == "!!bool"))' "${dir}/manifest.yaml")" || return 1
  LINES_NOW="$lines" SWITCHES="$switches" yq -p json -o json -I0 '
    (strenv(LINES_NOW) | split("\n")) as $lines | (strenv(SWITCHES) | @jsond) as $switches
    | map(select(.type != "secret")) | map(. as $s | . + {"value": ([
        ([$s | select(.manifest) | $switches | to_entries | .[] | select(.key == $s.key) | .value | tostring]),
        ([$s | select(.manifest | not) | $lines[] | select(sub("=.*", "") == $s.key) | sub("^[^=]*=", "")])] | map(.[]) | .[0])})' <<<"$list"
}

# _setting_mb <512MB> — as a number, in MB. Fails on anything else. Also reads
# 512m and 2g: the page never sends those, but undo puts back what was there.
_setting_mb() {
  [[ "$1" =~ ^([1-9][0-9]{0,6})([mMgG])[bB]?$ ]] || return 1
  if [[ "${BASH_REMATCH[2]}" == [gG] ]]; then echo $(( BASH_REMATCH[1] * 1024 )); else echo "${BASH_REMATCH[1]}"; fi
}
_setting_less() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 < b + 0) }'; }

setting_misfit() {
  local value="$2" type min max mb
  { read -r type; read -r min; read -r max; } < <(yq -p json -r '.type, .min, .max' <<<"$1")
  case "$type" in
    number)
      [[ "$value" =~ ^(-?[1-9][0-9]{0,11}|0)$ ]] || { echo "this must be a whole number"; return; }
      if [[ -n "$min" ]] && _setting_less "$value" "$min"; then echo "the lowest is ${min}"; return; fi
      if [[ -n "$max" ]] && _setting_less "$max" "$value"; then echo "the highest is ${max}"; fi ;;
    size)
      mb="$(_setting_mb "$value")" || { echo "this must be a size, such as 512MB or 2GB"; return; }
      if [[ -n "$min" ]] && (( mb < $(_setting_mb "$min") )); then echo "the lowest is ${min}"; return; fi
      if [[ -n "$max" ]] && (( mb > $(_setting_mb "$max") )); then echo "the highest is ${max}"; fi ;;
    choice)
      # One by one in the shell: == in yq reads a * as "anything". Capitals or
      # not: again for undo.
      while IFS= read -r min; do [[ "${min,,}" != "${value,,}" ]] || return 0; done < <(yq -p json -r '.options[].value' <<<"$1")
      echo "this is not one of the choices" ;;
    switch) [[ "$value" == true || "$value" == false ]] || echo "this must be true or false" ;;
    text)
      # Docker Compose fills in ${...} in settings.env, also a password's.
      if [[ "$value" == *[\$\"\'\\\`\#]* || "$value" == *[[:cntrl:]]* ]]; then echo "this can't contain \$, quotes, a backslash, # or a line break"
      elif [[ "$value" == ' '* || "$value" == *' ' ]]; then echo "this can't begin or end with a space"
      elif (( ${#value} > 500 )); then echo "this is longer than 500 characters"; fi ;;
    *) echo "this can't be set here" ;;
  esac
}

settings_check_declared() {
  local catalog org_catalog org=" " platform defaults app list one key type title default min max manifest options wrong
  local -A by=()
  catalog="$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")" || exit 1
  org_catalog="$(catalog_org_path "$QUARANTINE_REPO")"
  [[ ! -f "$org_catalog" ]] || org=" $(yq '(.apps // [])[].name' "$org_catalog" | paste -sd' ' -) "
  platform=" $(platform_env_keys "$catalog" "${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml" | paste -sd' ' -) " || exit 1
  defaults=" $(sed -nE 's/^([A-Z][A-Z0-9_]*)=.*/\1/p' "${QUARANTINE_CORE}/defaults.env" | paste -sd' ' -) "
  while read -r app; do
    [[ -n "$app" ]] || continue
    list="$(settings_of "$app")" || exit 1
    while read -r one; do
      { read -r key; read -r type; read -r title; read -r min; read -r max; read -r manifest; read -r options; read -r default; } \
        < <(yq -p json -r '.key, .type, .title, .min, .max, .manifest, (.options | length), .default' <<<"$one")
      wrong=""
      if [[ "$manifest" == true ]]; then
        [[ "$org" != *" ${app} "* ]] || wrong="belongs to the platform"
      elif [[ ! "$key" =~ $_ENVFILE_KEY_RE ]]; then wrong="is not a setting's name (use A-Z, 0-9 and _)"
      elif [[ "$platform" == *" ${key} "* ]]; then wrong="is set by the platform"
      elif [[ "$org" == *" ${app} "* && "$defaults" == *" ${key} "* ]]; then wrong="belongs to the platform"
      fi
      if [[ -n "$wrong" ]]; then :
      elif [[ -n "${by[$key]:-}" ]]; then wrong="is declared twice (${by[$key]} and ${app})"
      elif [[ -z "$title" ]]; then wrong="has no title"
      elif [[ ! "$type" =~ ^(text|number|size|choice|switch|secret)$ ]]; then wrong="has the unknown type '${type}'"
      elif [[ "$type" == choice && "$options" == 0 ]]; then wrong="has no options"
      elif [[ "$type" == number && ! "${min:-0}${max:+ }${max}" =~ ^-?[0-9.]+(\ -?[0-9.]+)?$ ]]; then wrong="has a min or max that is not a number"
      elif [[ "$type" == size ]] && ! { _setting_mb "${min:-1MB}" && _setting_mb "${max:-1MB}"; } >/dev/null; then wrong="has a min or max that is not a size such as 512MB"
      elif [[ "$type" == secret ]]; then [[ -z "$default" ]] || wrong="is a secret and has a default"
      elif [[ -n "$default" ]]; then
        wrong="$(setting_misfit "$one" "$default")"; [[ -z "$wrong" ]] || wrong="does not take its default: ${wrong}"
      fi
      [[ -z "$wrong" ]] || die "the setting ${key} of '${app}' ${wrong}"
      by[$key]="$app"
    done < <(yq -p json -o json -I0 '.[]' <<<"$list")
  done < <(yq '.components[] | select(has("settings")) | .name' "${QUARANTINE_CORE}/components.yaml"; yq '.apps[] | select(has("settings")) | .name' "$catalog")
}
