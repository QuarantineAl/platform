# shellcheck shell=bash
# lib/extensions.sh — organization extensions under extensions/.
#
# An organization can add its own CLI commands and hook into `quarantine
# start` (and the backup) without editing core files:
#
#   extensions/commands/<name>.sh   `quarantine <name> ...` runs it, when
#                                   <name> is not a core command.
#   extensions/hooks/env.sh         prints extra KEY=value lines for .env
#   extensions/hooks/pre-start.sh   runs before Traefik starts
#   extensions/hooks/post-start.sh  runs at the end of `quarantine start`
#   extensions/hooks/backup-paths.sh
#                                   prints extra host folders for
#                                   `quarantine backup run` (one per line)
#
# Every script is run with `bash` (never sourced), so it cannot change the
# CLI's own functions or variables. Hooks get three arguments: the
# organization's repo path, the environment name and the path of the
# decrypted secrets file. A missing script is skipped. Names must match
# ^[a-z][a-z0-9-]*$, so a name can never point outside extensions/.
#
# Needs lib/common.sh (die, shred_file, trap_add) and lib/envfile.sh
# (envfile_append) sourced first.
#
# <org_root>: the organization's repo (environments/, .sops.yaml,
# extensions/).
#
#   ext_command_path <org_root> <name>    path of a command, or return 1
#   ext_command_names <org_root>          every command name, sorted
#   ext_run_hook <org_root> <hook> [args...]
#                                         run a hook; 0 if there is none
#   ext_env_append <org_root> <env> <plaintext> <target_env>
#                                         add env.sh's lines to the .env

_EXT_NAME_RE='^[a-z][a-z0-9-]*$'

ext_command_path() {
  local org_root="$1" name="$2"
  local f="${org_root}/extensions/commands/${name}.sh"
  [[ "$name" =~ $_EXT_NAME_RE && -f "$f" ]] || return 1
  printf '%s\n' "$f"
}

ext_command_names() {
  local org_root="$1" f name
  local -a names=()
  for f in "${org_root}/extensions/commands/"*.sh; do
    [[ -f "$f" ]] || continue
    name="$(basename "$f" .sh)"
    [[ "$name" =~ $_EXT_NAME_RE ]] && names+=("$name")
  done
  (( ${#names[@]} == 0 )) || printf '%s\n' "${names[@]}" | LC_ALL=C sort
}

# _ext_hook_path <org_root> <hook>: path of the hook if it exists.
_ext_hook_path() {
  local org_root="$1" hook="$2"
  local f="${org_root}/extensions/hooks/${hook}.sh"
  [[ "$hook" =~ $_EXT_NAME_RE && -f "$f" ]] || return 1
  printf '%s\n' "$f"
}

ext_run_hook() {
  local org_root="$1" hook="$2" f
  shift 2
  [[ "$hook" =~ $_EXT_NAME_RE ]] || return 1
  f="$(_ext_hook_path "$org_root" "$hook")" || return 0
  # Same bash as the CLI, not whichever `bash` is first in PATH (on a Mac
  # that can be /bin/bash 3.2).
  "$BASH" "$f" "$@"
}

# The env hook's output can hold secrets, so it goes to a mode 600 temp file
# next to the .env (never to the terminal or the log), and through the same
# checks as settings.env: plain KEY=value lines, and no key the platform set
# except those listed in the core's defaults.env.
ext_env_append() {
  local org_root="$1" env="$2" plaintext="$3" target="$4"
  local out rc=0
  _ext_hook_path "$org_root" env >/dev/null || return 0

  out="$(mktemp "$(dirname "$target")/.env.ext.XXXXXX")"
  chmod 600 "$out"
  # %q: trap hooks are run with eval.
  trap_add "shred_file $(printf '%q' "$out")"

  ext_run_hook "$org_root" env "$org_root" "$env" "$plaintext" > "$out" || rc=$?
  if (( rc != 0 )); then
    shred_file "$out"
    die "extensions/hooks/env.sh failed (exit ${rc})"
  fi
  envfile_append "$out" "$target" "extensions/hooks/env.sh" "${QUARANTINE_CORE:-}/defaults.env"
  shred_file "$out"
}
