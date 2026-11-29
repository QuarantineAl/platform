#!/usr/bin/env bash
# install.sh — curl-able bootstrapper for quarantine.
#
# Usage: curl -fsSL <raw-url-to-this-file> | sudo bash
#
# Installs every system dependency quarantine needs (Docker + compose
# plugin, git, curl, age, sops, yq, flock), clones this repo to
# /opt/quarantine/repo (or updates it if already present), and symlinks
# bin/quarantine onto PATH at /usr/local/bin/quarantine.
#
# Supported platforms: Debian/Ubuntu (apt-get) on x86_64 or arm64 only —
# this project's verified deployment target is Ubuntu 24.04. Anything else:
# see docs/site/guides/environments/new-environment.md.
#
# Must run as root (everything it does — installing packages, writing to
# /opt and /usr/local/bin — needs it): curl ... | sudo bash.
#
# Private repo: set QUARANTINE_DEPLOY_KEY to a read-only deploy key (mode
# 600, owned by root) and QUARANTINE_REPO_URL to the repo's SSH address:
#   curl ... | sudo QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
#     QUARANTINE_REPO_URL=git@github.com:<org>/<repo>.git bash
# The checkout then keeps using that key (core.sshCommand).

set -euo pipefail

# The core repo by default. An organization that runs its own repo (the
# core plus its own apps and environments) passes that repo's address here.
QUARANTINE_REPO_URL="${QUARANTINE_REPO_URL:-https://github.com/QuarantineAl/platform.git}"
QUARANTINE_INSTALL_DIR="${QUARANTINE_INSTALL_DIR:-/opt/quarantine/repo}"
QUARANTINE_BIN_LINK="${QUARANTINE_BIN_LINK:-/usr/local/bin/quarantine}"
QUARANTINE_DEPLOY_KEY="${QUARANTINE_DEPLOY_KEY:-}"
QUARANTINE_KEYS_DIR="${QUARANTINE_KEYS_DIR:-/opt/quarantine/keys}"

# PIN CHECKPOINT: sops v3.13.3, yq (mikefarah) v4.53.3 (verified 2026-07-26).
# Installed by downloading the exact pinned Linux binary and verifying its
# SHA-256 against the hash recorded here (copied from each project's own
# published release checksums, cross-checked against a fresh download at
# pin time) — never installed via `apt-get install sops`/`apt-get install
# yq`, which either doesn't exist (sops) or resolves to an unrelated,
# incompatible tool (Debian/Ubuntu's `yq` package is kislyuk/yq, a Python
# wrapper with different expression syntax than the mikefarah/yq this
# entire codebase is written against — see lib/common.sh).
SOPS_VERSION="3.13.3"
YQ_VERSION="4.53.3"
SOPS_SHA256_AMD64="e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b"
SOPS_SHA256_ARM64="53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77"
YQ_SHA256_AMD64="fa52a4e758c63d38299163fbdd1edfb4c4963247918bf9c1c5d31d84789eded4"
YQ_SHA256_ARM64="578648e463a11c1b6db6010cbf41eafed6bee79466fcffa1bb446672cf7945ea"

log() { printf '\033[36m[install]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[install] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# Deploy key support. This script runs before any checkout exists, so it
# cannot source lib/repoaccess.sh: these are small copies of its checks.
# tests/test_repoaccess.sh runs them and checks the host keys match.

# install_check_ssh_url <url> — a deploy key works only with the SSH address,
# and only for github.com (the pinned host keys below are github.com's).
install_check_ssh_url() {
  [[ "$1" =~ ^git@github\.com:[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$1" != *..* ]] \
    || die "with QUARANTINE_DEPLOY_KEY set, QUARANTINE_REPO_URL must look like git@github.com:<org>/<repo>.git (SSH, github.com only). Got: '$1'"
}

# install_check_deploy_key <path> — absolute plain path (it goes into
# core.sshCommand unquoted), mode 600, owned by the user running this
# (root). ssh refuses a key others can read, so stop here with a clear
# message instead of a failed clone.
install_check_deploy_key() {
  local key="$1" got
  [[ "$key" =~ ^/[A-Za-z0-9._/-]+$ && "$key" != *..* ]] \
    || die "QUARANTINE_DEPLOY_KEY must be an absolute path using only letters, digits and . _ / -: '${key}'"
  [[ -f "$key" ]] || die "QUARANTINE_DEPLOY_KEY: no such file: ${key}"
  got="$(stat -c '%a %u' "$key" 2>/dev/null || stat -f '%Lp %u' "$key")"
  [[ "$got" == "600 $(id -u)" ]] \
    || die "${key} must be mode 600 and owned by root, or ssh will refuse it (run: chmod 600 ${key} && chown root:root ${key})"
}

# install_known_hosts — GitHub's published SSH host keys, the same list as
# repo_github_known_hosts in lib/repoaccess.sh (from the ssh_keys field of
# https://api.github.com/meta). Update both together.
install_known_hosts() {
  cat <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
github.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=
EOF
}

[[ "$(id -u)" -eq 0 ]] || die "must run as root — curl ... | sudo bash"
command -v apt-get >/dev/null 2>&1 \
  || die "this installer supports Debian/Ubuntu (apt-get) only — see docs/site/guides/environments/new-environment.md for other distros"

# Check the deploy key before installing anything.
if [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
  install_check_ssh_url "$QUARANTINE_REPO_URL"
  # known_hosts goes into core.sshCommand unquoted too.
  [[ "$QUARANTINE_KEYS_DIR" =~ ^/[A-Za-z0-9._/-]+$ && "$QUARANTINE_KEYS_DIR" != *..* ]] \
    || die "QUARANTINE_KEYS_DIR must be an absolute path using only letters, digits and . _ / -: '${QUARANTINE_KEYS_DIR}'"
  install_check_deploy_key "$QUARANTINE_DEPLOY_KEY"
fi

case "$(uname -m)" in
  x86_64) ARCH=amd64; SOPS_SHA256="$SOPS_SHA256_AMD64"; YQ_SHA256="$YQ_SHA256_AMD64" ;;
  aarch64|arm64) ARCH=arm64; SOPS_SHA256="$SOPS_SHA256_ARM64"; YQ_SHA256="$YQ_SHA256_ARM64" ;;
  *) die "unsupported architecture: $(uname -m) (only x86_64/arm64)" ;;
esac

# fetch_verified <url> <expected_sha256> <dest_path>
# Downloads to a tempfile first, verifies its checksum, and only then moves
# it into place — a failed/tampered download never reaches <dest_path>.
fetch_verified() {
  local url="$1" expected="$2" dest="$3" tmp actual
  tmp="$(mktemp)"
  curl -fsSL -o "$tmp" "$url" || { rm -f "$tmp"; die "failed to download ${url}"; }
  actual="$(sha256sum "$tmp" | awk '{print $1}')"
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$tmp"
    die "checksum mismatch for ${url}: expected ${expected}, got ${actual} — refusing to install"
  fi
  chmod +x "$tmp"
  mv "$tmp" "$dest"
}

log "updating apt package index"
apt-get update -qq

log "installing base packages: git curl age ca-certificates"
apt-get install -y -qq git curl age ca-certificates >/dev/null
if [[ -n "$QUARANTINE_DEPLOY_KEY" ]] && ! command -v ssh >/dev/null 2>&1; then
  log "installing openssh-client (for the deploy key)"
  apt-get install -y -qq openssh-client >/dev/null
fi

# Cap container logs at 5 files of 20 MB each. Without this Docker keeps every
# log line forever and the disk fills up. Written before Docker is installed so
# its first start already uses it; an existing config is left alone.
if [[ ! -f /etc/docker/daemon.json ]]; then
  log "writing /etc/docker/daemon.json (container log rotation)"
  mkdir -p /etc/docker
  cat > /etc/docker/daemon.json <<'JSON'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "5" }
}
JSON
  if command -v docker >/dev/null 2>&1; then
    log "Docker is already installed: run 'systemctl restart docker' when a short outage is fine, then 'quarantine start'. Only containers created after that get the cap."
  fi
fi

if ! command -v docker >/dev/null 2>&1; then
  log "installing Docker (official convenience script: get.docker.com)"
  curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null 2>&1 \
  || die "docker compose (v2 plugin) not found after Docker install — see docs/site/guides/environments/new-environment.md"

log "installing sops v${SOPS_VERSION}"
fetch_verified \
  "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.${ARCH}" \
  "$SOPS_SHA256" /usr/local/bin/sops

log "installing yq v${YQ_VERSION} (mikefarah/yq)"
fetch_verified \
  "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_${ARCH}" \
  "$YQ_SHA256" /usr/local/bin/yq

command -v flock >/dev/null 2>&1 \
  || die "flock not found (part of util-linux — expected preinstalled on any standard Debian/Ubuntu host)"

if [[ -d "${QUARANTINE_INSTALL_DIR}/.git" ]]; then
  log "updating existing checkout at ${QUARANTINE_INSTALL_DIR}"
  if [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
    log "QUARANTINE_DEPLOY_KEY is only used for a new clone; to switch this checkout run: quarantine repo use-deploy-key --url ${QUARANTINE_REPO_URL} --key ${QUARANTINE_DEPLOY_KEY}"
  fi
  git -C "$QUARANTINE_INSTALL_DIR" pull --ff-only
elif [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
  # Same ssh command as `quarantine repo use-deploy-key`: only this key,
  # only GitHub's pinned host keys. Paths were checked above, so they need
  # no quoting inside it.
  known_hosts="${QUARANTINE_KEYS_DIR}/known_hosts"
  ssh_cmd="ssh -i ${QUARANTINE_DEPLOY_KEY} -o IdentitiesOnly=yes -o UserKnownHostsFile=${known_hosts} -o StrictHostKeyChecking=yes"
  mkdir -p "$QUARANTINE_KEYS_DIR"
  install_known_hosts > "$known_hosts"
  chmod 644 "$known_hosts"
  log "cloning ${QUARANTINE_REPO_URL} to ${QUARANTINE_INSTALL_DIR} with the deploy key"
  mkdir -p "$(dirname "$QUARANTINE_INSTALL_DIR")"
  GIT_SSH_COMMAND="$ssh_cmd" git clone --depth 1 "$QUARANTINE_REPO_URL" "$QUARANTINE_INSTALL_DIR"
  git -C "$QUARANTINE_INSTALL_DIR" config core.sshCommand "$ssh_cmd"
else
  log "cloning ${QUARANTINE_REPO_URL} to ${QUARANTINE_INSTALL_DIR}"
  mkdir -p "$(dirname "$QUARANTINE_INSTALL_DIR")"
  git clone --depth 1 "$QUARANTINE_REPO_URL" "$QUARANTINE_INSTALL_DIR"
fi

chmod +x "${QUARANTINE_INSTALL_DIR}/bin/quarantine"
ln -sf "${QUARANTINE_INSTALL_DIR}/bin/quarantine" "$QUARANTINE_BIN_LINK"

log "installed. Next: quarantine init"
