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
