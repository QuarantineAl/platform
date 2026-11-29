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
#   envfile_append <source> <target_env> <label>
#                     checks <source>, then appends its lines to the
#                     generated .env. <label> is the name used in errors.
#   settings_set <file> <KEY> <value>
#                     sets one KEY=value line, keeping everything else.

_ENVFILE_LINE_RE='^[A-Z][A-Z0-9_]*=.*$'
_ENVFILE_KEY_RE='^[A-Z][A-Z0-9_]*$'

envfile_append() {
  local src="$1" target="$2" label="$3"
  local line key n=0
  local -a keep=()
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
    # The platform's own values (DOMAIN, secrets, ...) always win.
    if grep -q "^${key}=" "$target"; then
      die "${label}:${n}: ${key} is set by the platform and cannot be overridden"
    fi
    # The same key twice is almost always a mistake; say which line won't count.
    [[ -z "${seen[$key]:-}" ]] || die "${label}:${n}: ${key} is already set on line ${seen[$key]}"
    seen[$key]="$n"
    keep+=("$line")
  done < "$src"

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
