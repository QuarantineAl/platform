# shellcheck shell=bash
# lib/repoaccess.sh — read a private repo over SSH with a deploy key.
#
# Needs lib/common.sh (log, die) sourced first. Used by
# `quarantine repo use-deploy-key`. install.sh keeps its own small copy of
# the checks and host keys, because it runs before any checkout exists;
# tests/test_repoaccess.sh fails when the host keys differ.
#
# Who reads the key: root on the host (the CLI, `quarantine upgrade` from
# the nightly timer), and the deploy workflow inside the GitHub runner
# container. That container (myoung34/github-runner) runs workflow steps as
# uid 0, has /usr/bin/ssh and git, and mounts /opt/quarantine at the same
# path. So one root-owned mode 600 key in /opt/quarantine/keys works for
# every caller, and the same core.sshCommand works on the host and in CI.

# GitHub's SSH host keys for github.com, pinned here so the first connection
# is checked against a known key instead of trusting whatever answers
# (ssh-keyscan would do that). From the `ssh_keys` field of
# https://api.github.com/meta (checked 2026-11-29). If GitHub rotates a key,
# copy the new list from there into this function and into install.sh.
repo_github_known_hosts() {
  cat <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
github.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=
EOF
}

# _repo_safe_path <path> — true for an absolute path made of plain
# characters only. git runs core.sshCommand through a shell, so allowing
# only these means the paths never need quoting there.
_repo_safe_path() {
  [[ "$1" =~ ^/[A-Za-z0-9._/-]+$ && "$1" != *..* ]]
}

# repo_ssh_command <key_file> <known_hosts_file> — the ssh command for git:
# offer only this key, and accept only the pinned host keys.
repo_ssh_command() {
  local key="$1" known_hosts="$2" p
  for p in "$key" "$known_hosts"; do
    _repo_safe_path "$p" \
      || die "path must be absolute and use only letters, digits and . _ / -: '${p}'"
  done
  printf 'ssh -i %s -o IdentitiesOnly=yes -o UserKnownHostsFile=%s -o StrictHostKeyChecking=yes\n' \
    "$key" "$known_hosts"
}

# _repo_stat_mode_uid <file> — prints "<octal mode> <owner uid>". GNU stat
# (Linux servers) first, then BSD stat (macOS, where tests also run).
_repo_stat_mode_uid() {
  stat -c '%a %u' "$1" 2>/dev/null || stat -f '%Lp %u' "$1"
}

# repo_check_key <key_file> — the key must exist, be mode 600 and be owned
# by root. ssh itself refuses a key others can read.
#
# "root" is checked as "the uid running this", which is root for every real
# caller: the CLI and install.sh run as root, and so do the runner's
# workflow steps. That way the tests, which run as a normal user, check the
# same rule without a special case. REPO_KEY_OWNER_UID is only for tests.
repo_check_key() {
  local key="$1" want_uid="${REPO_KEY_OWNER_UID:-$(id -u)}" got
  [[ -f "$key" ]] || die "deploy key not found: ${key}"
  got="$(_repo_stat_mode_uid "$key")" || die "cannot read the mode of ${key}"
  [[ "$got" == "600 ${want_uid}" ]] \
    || die "${key} must be mode 600 and owned by root (run: chmod 600 ${key} && chown root:root ${key})"
}

# repo_validate_url <url> — only git@github.com:<org>/<repo>[.git]. The
# pinned host keys are github.com's, so no other host can be checked.
repo_validate_url() {
  local url="$1"
  [[ "$url" =~ ^git@github\.com:[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$url" != *..* ]] \
    || die "--url must look like git@github.com:<org>/<repo>.git (SSH, github.com only: the pinned host keys are github.com's). Got: '${url}'"
}

# repo_write_known_hosts <file> — writes the pinned host keys, mode 644.
# Written to a temp file first, so a reader never sees half a file.
repo_write_known_hosts() {
  local file="$1" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  if ! repo_github_known_hosts > "$tmp" || ! chmod 644 "$tmp" || ! mv "$tmp" "$file"; then
    rm -f "$tmp"
    die "could not write ${file}"
  fi
}

# repo_use_deploy_key <repo_dir> <url> <key_file> <known_hosts_file>
# Two runs. First run (no key yet): make the key, print its public half,
# stop. Second run (key added on GitHub): write known_hosts, test the key
# with `git ls-remote`, and only if that works set core.sshCommand and
# origin in <repo_dir>. Safe to run again. The private key is never printed.
repo_use_deploy_key() {
  local repo="$1" url="$2" key="$3" known_hosts="$4" ssh_cmd
  repo_validate_url "$url"
  ssh_cmd="$(repo_ssh_command "$key" "$known_hosts")" || exit 1
  git -C "$repo" remote get-url origin >/dev/null 2>&1 \
    || die "${repo} is not a git checkout with an 'origin' remote"

  if [[ ! -e "$key" ]]; then
    _repo_make_key "$key"
    # stdout: the public key alone, so it can be copied or piped.
    cat "${key}.pub"
    log "add the public key above to the repo as a read-only deploy key: on GitHub, Settings -> Deploy keys -> Add deploy key, and leave 'Allow write access' off"
    log "then run the same command again; it tests the key and switches the repo to ${url}"
    return 0
  fi

  repo_check_key "$key"
  mkdir -p "$(dirname "$known_hosts")"
  repo_write_known_hosts "$known_hosts"

  # Test with the key before changing anything. GIT_SSH_COMMAND wins over
  # any core.sshCommand already in the checkout.
  if ! GIT_SSH_COMMAND="$ssh_cmd" GIT_TERMINAL_PROMPT=0 git ls-remote "$url" HEAD >/dev/null; then
    die "git ls-remote ${url} with the deploy key failed, so nothing was changed. Is the key added to the repo as a deploy key? The public key is in ${key}.pub"
  fi
  log "the deploy key can read ${url}"

  # Remember the old values, so a failed last check can put them back.
  local old_url old_cmd had_cmd=0
  old_url="$(git -C "$repo" remote get-url origin)"
  if old_cmd="$(git -C "$repo" config --get core.sshCommand)"; then had_cmd=1; fi

  # core.sshCommand first: with an https origin it is simply not used.
  git -C "$repo" config core.sshCommand "$ssh_cmd"
  [[ "$old_url" == "$url" ]] || git -C "$repo" remote set-url origin "$url"

  # Last check: the checkout's own settings work, the way `quarantine
  # upgrade` and the deploy workflow will use them.
  if ! env -u GIT_SSH_COMMAND GIT_TERMINAL_PROMPT=0 git -C "$repo" ls-remote origin HEAD >/dev/null; then
    git -C "$repo" remote set-url origin "$old_url"
    if (( had_cmd )); then
      git -C "$repo" config core.sshCommand "$old_cmd"
    else
      git -C "$repo" config --unset core.sshCommand || true
    fi
    die "the checkout could not reach ${url} with its new settings; put the old ones back, nothing was changed"
  fi

  if [[ "$old_url" == "$url" ]]; then
    log "origin was already ${url}; core.sshCommand is set"
  else
    log "origin is now ${url} (was ${old_url}); core.sshCommand is set"
  fi
  log "done. 'quarantine upgrade' now fetches with the deploy key"
}

# _repo_make_key <key_file> — a new ed25519 key with no passphrase (it is
# used unattended). umask 077 so the private key is never readable by
# others, not even for a moment. Never overwrites a file.
_repo_make_key() {
  local key="$1" dir
  dir="$(dirname "$key")"
  if [[ ! -d "$dir" ]]; then
    (umask 077 && mkdir -p "$dir") || die "could not create ${dir}"
  fi
  [[ ! -e "$key" && ! -e "${key}.pub" ]] \
    || die "${key} or ${key}.pub already exists; not overwriting it"
  (umask 077 && ssh-keygen -q -t ed25519 -N '' -C "quarantine-deploy-key@$(hostname)" -f "$key") \
    || die "ssh-keygen failed to create ${key}"
  chmod 600 "$key"
  chmod 644 "${key}.pub"
  log "created a new deploy key: ${key}"
}
