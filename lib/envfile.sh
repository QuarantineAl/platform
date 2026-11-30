# shellcheck shell=bash
# lib/envfile.sh — environments/<env>/settings.env, the organization's own
# plain (non-secret) settings, such as ORG_NAME for the GitHub runners.
#
# settings.env is a list of KEY=value lines. Nothing else is allowed (no
# `export`, no spaces around `=`, no Windows line endings), so a typo stops
# `quarantine start` instead of quietly doing the wrong thing.
#
# Needs lib/common.sh (die) sourced first.
#
#   envfile_defaults <defaults_file> <target_env>
#                     checks the core's defaults.env, then writes its lines
#                     to the start of the generated .env.
#   envfile_append <source> <target_env> <label> [<defaults_file>]
#                     checks <source>, then appends its lines to the
#                     generated .env. <label> is the name used in errors.
#                     A key listed in <defaults_file> may be changed: its
#                     old line is dropped, so the key is written once.
#   settings_set <file> <KEY> <value>
#                     sets one KEY=value line, keeping everything else.

_ENVFILE_LINE_RE='^[A-Z][A-Z0-9_]*=.*$'
_ENVFILE_KEY_RE='^[A-Z][A-Z0-9_]*$'

envfile_defaults() {
  local src="$1" target="$2" line n=0
  [[ -f "$src" ]] || die "${src} is missing; it ships with the core"
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == *$'\r'* || ! "$line" =~ $_ENVFILE_LINE_RE ]]; then
      die "defaults.env:${n}: expected KEY=value"
    fi
    printf '%s\n' "$line" >> "$target"
  done < "$src"
}

envfile_append() {
  local src="$1" target="$2" label="$3" defaults="${4:-}"
  local line key n=0
  local -a keep=() replace=()
  local -A seen=()

  # No settings file is fine: there is just nothing to add.
  [[ -f "$src" ]] || return 0

  # Check every line first, so a bad file appends nothing.
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == *$'\r'* || ! "$line" =~ $_ENVFILE_LINE_RE ]]; then
      die "${label}:${n}: expected KEY=value"
    fi
    key="${line%%=*}"
    # A key from defaults.env may be changed. Any other value the platform
    # set (DOMAIN, secrets, ...) always wins.
    if grep -q "^${key}=" "$target"; then
      if [[ -n "$defaults" && -f "$defaults" ]] && grep -q "^${key}=" "$defaults"; then
        replace+=("$key")
      else
        die "${label}:${n}: ${key} is set by the platform and cannot be overridden"
      fi
    fi
    # The same key twice is almost always a mistake; say which line won't count.
    [[ -z "${seen[$key]:-}" ]] || die "${label}:${n}: ${key} is already set on line ${seen[$key]}"
    seen[$key]="$n"
    keep+=("$line")
  done < "$src"

  # Drop the default lines being changed, so each key is in .env once.
  # Rewritten in place: no second copy of the secrets in a temp file.
  if (( ${#replace[@]} > 0 )); then
    local -a rest=()
    while IFS= read -r line || [[ -n "$line" ]]; do
      key="${line%%=*}"
      [[ " ${replace[*]} " == *" ${key} "* ]] || rest+=("$line")
    done < "$target"
    printf '%s\n' "${rest[@]}" > "$target"
  fi
  (( ${#keep[@]} == 0 )) || printf '%s\n' "${keep[@]}" >> "$target"
}

settings_set() {
  local file="$1" key="$2" value="$3" tmp
  [[ "$key" =~ $_ENVFILE_KEY_RE ]] || die "invalid setting name '${key}' (use A-Z, 0-9 and _)"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || die "the value for ${key} must be a single line"

  [[ -f "$file" ]] || : > "$file"
  tmp="$(mktemp "${file}.XXXXXX")"
  # cp -p first so the new file keeps the old one's permissions (mktemp
  # makes it 600). Values go through ENVIRON, not -v, so awk does not touch
  # backslashes.
  if ! cp -p "$file" "$tmp" || ! SET_KEY="$key" SET_VALUE="$value" awk '
      BEGIN { k = ENVIRON["SET_KEY"]; line = k "=" ENVIRON["SET_VALUE"]; done = 0 }
      index($0, k "=") == 1 { if (!done) { print line; done = 1 }; next }
      { print }
      END { if (!done) print line }
    ' "$file" > "$tmp"; then
    rm -f "$tmp"
    die "failed to update ${file}"
  fi
  mv "$tmp" "$file"
}
