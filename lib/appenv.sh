# shellcheck shell=bash
# lib/appenv.sh — per-app secrets files.
#
# A person-supplied secret for one app (an API key, an SMTP password) lives in
# environments/<env>/apps/<app>.sops.env: a SOPS-encrypted dotenv file.
# `quarantine start` decrypts each one to <app>.env next to it (mode 600,
# git-ignored), and the app's compose fragment loads it with:
#
#   env_file:
#     - path: ../../../environments/${QUARANTINE_ENV}/apps/<app>.env
#       required: false
#
# The CLI never reads the keys inside; only that app's containers see them.
#
# Needs lib/common.sh (die, age_key_path, shred_file, trap_add) sourced first.
#
# <org_root>: the organization's repo (environments/, .sops.yaml, extensions/).
#
#   appenv_sync <org_root> <env>
#       Removes <app>.env files whose <app>.sops.env is gone, then decrypts
#       every <app>.sops.env. If one fails to decrypt, its old <app>.env is
#       removed too (it may hold a value someone just replaced), the other
#       apps are still synced, and then it stops with an error naming the app.
#
#   appenv_set <org_root> <env> <app>
#       Reads KEY=value lines on stdin and sets each one in
#       environments/<env>/apps/<app>.sops.env, creating the file (and the
#       folder) when needed and keeping every other key. Values never go
#       into a command's arguments, and the plaintext only ever sits in a
#       mode-600 temp file next to the target, shredded afterwards. Used by
#       `quarantine machine onboard --deliver-to`.
#
#   appenv_get <org_root> <env> <app> <KEY>
#       Prints KEY's value from that file (empty when the file or key is
#       missing). For values that are safe to print, such as a client id.

# _appenv_quote: reads sops's dotenv output on stdin, writes KEY="value"
# lines that compose takes literally. Without the quotes compose would expand
# a `$` inside a value and cut the value at ` #`. sops writes a newline in a
# value as \n, and compose turns \n inside double quotes back into a newline.
_appenv_quote() {
  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    # Skip blank lines and comments; compose does not need them.
    [[ "$line" == *=* && "$line" != '#'* ]] || continue
    key="${line%%=*}"
    val="${line#*=}"
    val="${val//\\/\\\\}"     # \  -> \\
    val="${val//\\\\n/\\n}"   # ...but keep sops's \n as \n
    val="${val//\"/\\\"}"     # "  -> \"
    val="${val//\$/\$\$}"     # $  -> $$
    printf '%s="%s"\n' "$key" "$val"
  done
}

appenv_sync() {
  local org_root="$1" env="$2"
  local dir="${org_root}/environments/${env}/apps"
  local age_key f app tmp plain
  local -a failed=()

  # Most environments have no per-app secrets at all.
  [[ -d "$dir" ]] || return 0
  age_key="$(age_key_path "$env")"

  # Temp files left by a run that was killed halfway hold plaintext: wipe them.
  for f in "$dir"/.?*.env.??????; do
    [[ -f "$f" ]] && shred_file "$f"
  done

  # A decrypted file whose encrypted source was deleted must not linger.
  # Done before decrypting, so it happens even if a decrypt below fails.
  for f in "$dir"/*.env; do
    [[ -f "$f" ]] || continue
    [[ "$f" == *.sops.env ]] && continue
    [[ -f "${f%.env}.sops.env" ]] || shred_file "$f"
  done

  for f in "$dir"/*.sops.env; do
    [[ -f "$f" ]] || continue
    app="$(basename "$f" .sops.env)"
    # Decrypt into a temp file in the same folder, then rename it into place,
    # so <app>.env is never half-written. mktemp makes it mode 600.
    tmp="$(mktemp "${dir}/.${app}.env.XXXXXX")"
    chmod 600 "$tmp"
    # %q: the path comes from a file name, and trap hooks are run with eval.
    trap_add "shred_file $(printf '%q' "$tmp")"
    # stderr is dropped: a sops error can quote parts of the file.
    if ! plain="$(SOPS_AGE_KEY_FILE="$age_key" sops -d --input-type dotenv --output-type dotenv "$f" 2>/dev/null)"; then
      shred_file "$tmp"
      shred_file "${dir}/${app}.env"
      failed+=("$app")
      continue
    fi
    printf '%s\n' "$plain" | _appenv_quote > "$tmp"
    plain=""
    mv -f "$tmp" "${dir}/${app}.env"
  done

  if (( ${#failed[@]} > 0 )); then
    die "could not decrypt the secrets file for app(s): ${failed[*]} in ${dir} (check the age key at ${age_key}, or run 'sops -d' on the file by hand). Their old decrypted copies were removed."
  fi
}

appenv_set() {
  local org_root="$1" env="$2" app="$3"
  local dir="${org_root}/environments/${env}/apps" f age_key tmp enc line key
  local -A new=()
  local -a order=()

  [[ "$app" =~ ^[a-z][a-z0-9-]*$ ]] || die "invalid app name '${app}'"
  age_key="$(age_key_path "$env")"
  [[ -f "$age_key" ]] || die "age key not found for environment '${env}': ${age_key}"
  f="${dir}/${app}.sops.env"

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    [[ "$line" =~ ^[A-Z][A-Z0-9_]*= && "$line" != *$'\r'* ]] || die "appenv_set: expected KEY=value lines"
    key="${line%%=*}"
    [[ -n "${new[$key]+set}" ]] || order+=("$key")
    new[$key]="${line#*=}"
  done
  (( ${#order[@]} > 0 )) || die "appenv_set: nothing to set"

  mkdir -p "$dir"
  # Named like appenv_sync's temp files, so a run killed halfway is wiped
  # by the next sync.
  tmp="$(mktemp "${dir}/.${app}.env.XXXXXX")"
  enc="$(mktemp "${dir}/.${app}.sops.env.XXXXXX")"
  chmod 600 "$tmp"
  trap_add "shred_file $(printf '%q' "$tmp"); rm -f $(printf '%q' "$enc")"

  # The keys already there, minus the ones being set. stderr is dropped: a
  # sops error can quote parts of the file.
  if [[ -f "$f" ]]; then
    SOPS_AGE_KEY_FILE="$age_key" sops -d --input-type dotenv --output-type dotenv "$f" 2>/dev/null > "$tmp" \
      || { shred_file "$tmp"; rm -f "$enc"; die "could not decrypt ${f} (check the age key at ${age_key})"; }
    local -a rest=()
    while IFS= read -r line || [[ -n "$line" ]]; do
      key="${line%%=*}"
      [[ -n "${new[$key]+set}" ]] || rest+=("$line")
    done < "$tmp"
    if (( ${#rest[@]} > 0 )); then printf '%s\n' "${rest[@]}" > "$tmp"; else : > "$tmp"; fi
  fi
  for key in "${order[@]}"; do
    printf '%s=%s\n' "$key" "${new[$key]}" >> "$tmp"
  done

  # --filename-override: the org's .sops.yaml picks the key by the target's
  # path, not the temp file's.
  if ! SOPS_AGE_KEY_FILE="$age_key" sops --config "${org_root}/.sops.yaml" -e \
      --input-type dotenv --output-type dotenv --filename-override "$f" "$tmp" > "$enc" 2>/dev/null; then
    shred_file "$tmp"; rm -f "$enc"
    die "could not encrypt ${f} (does ${org_root}/.sops.yaml have a rule for environments/${env}?)"
  fi
  shred_file "$tmp"
  # Ciphertext, committed to git like every other .sops.env: not mktemp's 600.
  chmod 644 "$enc"
  mv -f "$enc" "$f"
}

# appenv_get <org_root> <env> <app> <KEY> — KEY's value in the app's
# .sops.env; empty when the file or the key is missing.
appenv_get() {
  local org_root="$1" env="$2" app="$3" key="$4" f plain line
  f="${org_root}/environments/${env}/apps/${app}.sops.env"
  [[ -f "$f" ]] || return 0
  plain="$(SOPS_AGE_KEY_FILE="$(age_key_path "$env")" sops -d --input-type dotenv --output-type dotenv "$f" 2>/dev/null)" \
    || die "could not decrypt ${f}"
  line="$(grep -E "^${key}=" <<<"$plain" | tail -n 1)" || true
  plain=""
  printf '%s\n' "${line#*=}"
}
