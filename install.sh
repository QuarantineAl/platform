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
# With an organization repo (--org <url> or QUARANTINE_ORG_URL), it sets up
# the pinned layout instead: clones the org to /opt/quarantine/org, fetches
# the core release its quarantine.yaml pins into /opt/quarantine/core/<version>,
# points /opt/quarantine/core/current and /usr/local/bin/quarantine at it,
# and writes `org:` to /opt/quarantine/quarantine.yaml:
#   curl ... | sudo bash -s -- --org https://github.com/<org>/<repo>.git
#
# For a new organization on an empty server (--setup): checks the server,
# installs the newest release and starts `quarantine setup`, which asks for
# the rest in the terminal:
#   curl ... | sudo bash -s -- --setup [--version X.Y.Z] [--env dev|prod]
# A second server joins the first one's panel, whose page shows the command:
#   curl ... | sudo bash -s -- --setup --version X.Y.Z --join <panel> --domain <name>
#
# Supported platforms: Debian/Ubuntu (apt-get) on x86_64 or arm64 only —
# this project's verified deployment target is Ubuntu 24.04. Anything else:
# see docs/site/guides/environments/new-environment.md.
#
# Must run as root (everything it does — installing packages, writing to
# /opt and /usr/local/bin — needs it): curl ... | sudo bash.
#
# Private repo: set QUARANTINE_DEPLOY_KEY to a read-only deploy key (mode
# 600, owned by root) and QUARANTINE_REPO_URL (or, with --org, the org
# address) to the repo's SSH address:
#   curl ... | sudo QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
#     QUARANTINE_REPO_URL=git@github.com:<org>/<repo>.git bash
# The checkout then keeps using that key (core.sshCommand).

set -euo pipefail

# The core repo by default. An organization that runs its own repo (the
# core plus its own apps and environments) passes that repo's address here.
QUARANTINE_REPO_URL="${QUARANTINE_REPO_URL:-https://github.com/QuarantineAl/platform.git}"
# The organization's repo, for the pinned layout. Empty: the layout above.
QUARANTINE_ORG_URL="${QUARANTINE_ORG_URL:-}"
QUARANTINE_ROOT="${QUARANTINE_ROOT:-/opt/quarantine}"
QUARANTINE_INSTALL_DIR="${QUARANTINE_INSTALL_DIR:-${QUARANTINE_ROOT}/repo}"
QUARANTINE_CONFIG_FILE="${QUARANTINE_CONFIG_FILE:-${QUARANTINE_ROOT}/quarantine.yaml}"
QUARANTINE_BIN_LINK="${QUARANTINE_BIN_LINK:-/usr/local/bin/quarantine}"
QUARANTINE_DEPLOY_KEY="${QUARANTINE_DEPLOY_KEY:-}"
QUARANTINE_KEYS_DIR="${QUARANTINE_KEYS_DIR:-${QUARANTINE_ROOT}/keys}"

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

# install_check_ssh_url <url> [name] — a deploy key works only with the SSH
# address, and only for github.com (the pinned host keys below are
# github.com's). [name] is the setting the address came from.
install_check_ssh_url() {
  [[ "$1" =~ ^git@github\.com:[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$1" != *..* ]] \
    || die "with QUARANTINE_DEPLOY_KEY set, ${2:-QUARANTINE_REPO_URL} must look like git@github.com:<org>/<repo>.git (SSH, github.com only). Got: '$1'"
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

# install_parse_args — sets QUARANTINE_ORG_URL, or SETUP with its version
# (empty: the newest), environment, and for a second server the panel it
# joins and its domain.
SETUP="" SETUP_VERSION="" SETUP_ENV="" SETUP_JOIN="" SETUP_DOMAIN=""
install_parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --org)
        [[ -n "${2:-}" ]] || die "--org needs the organization repo's address"
        QUARANTINE_ORG_URL="$2"; shift 2 ;;
      --setup) SETUP=1; shift ;;
      --version)
        [[ "${2:-}" =~ ^v?([0-9]+\.[0-9]+\.[0-9]+)$ ]] || die "--version needs a release, like 1.38.0"
        SETUP_VERSION="${BASH_REMATCH[1]}"; shift 2 ;;
      --env)
        [[ "${2:-}" == dev || "${2:-}" == prod ]] || die "--env is dev or prod"
        SETUP_ENV="$2"; shift 2 ;;
      --join)
        [[ "${2:-}" =~ ^https://[a-z0-9.-]+(:[0-9]+)?/?$ ]] || die "--join needs the panel's address, like https://panel.example.com"
        SETUP_JOIN="$2"; shift 2 ;;
      --domain)
        [[ "${2:-}" =~ ^[A-Za-z0-9.-]+$ ]] || die "--domain needs a name, like dev.example.com"
        SETUP_DOMAIN="$2"; shift 2 ;;
      *) die "unknown option: $1 (use --org <url>, or --setup [--version X.Y.Z] [--env dev|prod] [--join <panel>] [--domain <name>])" ;;
    esac
  done
  [[ -n "$SETUP" || -z "${SETUP_VERSION}${SETUP_ENV}${SETUP_JOIN}${SETUP_DOMAIN}" ]] || die "--version, --env, --join and --domain go with --setup"
  if [[ -n "$SETUP_JOIN" ]]; then
    [[ "$SETUP_ENV" != prod ]] || die "prod keeps a panel of its own, so only a dev server can join another one's"
    SETUP_ENV=dev
    [[ -z "$SETUP_VERSION" || "$(printf '%s\n' 1.41.0 "$SETUP_VERSION" | sort -V | head -n 1)" == 1.41.0 ]] \
      || die "--join needs platform 1.41.0 or newer, and this asks for ${SETUP_VERSION}"
  fi
  [[ -z "$SETUP" || -z "$QUARANTINE_ORG_URL" ]] || die "use --setup for a new organization, or --org for one that has a repository"
}

# install_check_host — can this server run the platform? One line for each
# thing it looks at, so all problems show at once. Changes nothing.
install_check_host() {
  local host="${QUARANTINE_HOST_ROOT:-}" bad=0 id name arch memory free dir ports="" port
  ok() { printf ' ✓ %s\n' "$1"; }
  no() { printf ' ✗ %s\n' "$1"; bad=1; }
  id="$(sed -n 's/^ID=//p' "${host}/etc/os-release" 2>/dev/null | tr -d '"')"
  name="$(sed -n 's/^PRETTY_NAME=//p' "${host}/etc/os-release" 2>/dev/null | tr -d '"')"
  case "$id" in debian|ubuntu) ok "$name" ;; *) no "${name:-this system}: it must be Debian or Ubuntu" ;; esac
  arch="$(uname -m)"
  case "$arch" in x86_64|aarch64|arm64) ok "$arch" ;; *) no "${arch}: the processor must be x86_64 or arm64" ;; esac
  # A machine sold with 4 GB reports a little less.
  memory="$(awk '/^MemTotal:/ { print $2 }' "${host}/proc/meminfo" 2>/dev/null)"
  if (( ${memory:-0} >= 3500000 )); then ok "$(( (memory + 500000) / 1000000 )) GB memory"
  else no "$(( ${memory:-0} / 1000 )) MB memory: it needs 4 GB"; fi
  for dir in /opt /var/lib; do
    free="$(df -Pk "$dir" 2>/dev/null | awk 'NR == 2 { print $4 }')"
    if (( ${free:-0} < 30000000 )); then no "$(( ${free:-0} / 1000000 )) GB free in ${dir}: it needs 30 GB"; free=""; break; fi
  done
  [[ -z "$free" ]] || ok "$(( free / 1000000 )) GB disk free"
  for port in 80 443; do
    if ss -Hltn 2>/dev/null | awk '{ print $4 }' | grep -q ":${port}\$"; then ports+=" ${port}"; fi
  done
  if [[ -z "$ports" ]]; then ok "ports 80 and 443 are free"
  else no "another program uses port${ports}; stop it first (see: ss -ltnp)"; fi
  return "$bad"
}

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

# install_docker — its output is long. In setup it goes to setup.log, and the
# terminal shows the end of it when it fails.
install_docker() {
  local log="${QUARANTINE_ROOT}/setup.log"
  if [[ -z "${SETUP:-}" ]]; then
    curl -fsSL https://get.docker.com | sh
    return
  fi
  mkdir -p "$QUARANTINE_ROOT"
  (umask 077 && : >> "$log")
  if ! curl -fsSL https://get.docker.com | sh >> "$log" 2>&1; then
    tail -n 12 "$log" >&2
    die "Docker could not be installed; see ${log}"
  fi
}

# apt_update — a new server is often still updating itself, and holds apt's
# lock for some minutes. Waits up to five.
apt_update() {
  local out waited=0
  until out="$(apt-get update -qq 2>&1)"; do
    [[ "$out" == *"ould not get lock"* || "$out" == *"nable to lock"* ]] || die "apt-get update failed: ${out}"
    (( waited < 300 )) || die "another program still uses apt. Try again in a few minutes: ${out}"
    (( waited > 0 )) || log "the server is still updating itself; waiting for that"
    sleep 10
    waited=$((waited + 10))
  done
}

# install_deps — Docker, git, curl, age, sops, yq; checks flock.
install_deps() {
  case "$(uname -m)" in
    x86_64) ARCH=amd64; SOPS_SHA256="$SOPS_SHA256_AMD64"; YQ_SHA256="$YQ_SHA256_AMD64" ;;
    aarch64|arm64) ARCH=arm64; SOPS_SHA256="$SOPS_SHA256_ARM64"; YQ_SHA256="$YQ_SHA256_ARM64" ;;
    *) die "unsupported architecture: $(uname -m) (only x86_64/arm64)" ;;
  esac

  log "updating apt package index"
  apt_update

  log "installing base packages: git curl age ca-certificates wireguard-tools qrencode"
  apt-get -o DPkg::Lock::Timeout=300 install -y -qq git curl age ca-certificates wireguard-tools qrencode >/dev/null
  if [[ -n "$QUARANTINE_DEPLOY_KEY" ]] && ! command -v ssh >/dev/null 2>&1; then
    log "installing openssh-client (for the deploy key)"
    apt-get -o DPkg::Lock::Timeout=300 install -y -qq openssh-client >/dev/null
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
    install_docker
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
}

# install_clone <url> <dir> [git clone options...] — clones <url> to <dir>,
# with the deploy key when QUARANTINE_DEPLOY_KEY is set, or updates an
# existing clone with a fast-forward pull.
install_clone() {
  local url="$1" dir="$2"
  shift 2
  if [[ -d "${dir}/.git" ]]; then
    log "updating existing checkout at ${dir}"
    if [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
      log "QUARANTINE_DEPLOY_KEY is only used for a new clone; to switch this checkout run: quarantine repo use-deploy-key --url ${url} --key ${QUARANTINE_DEPLOY_KEY}"
    fi
    git -C "$dir" pull --ff-only
  elif [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
    # Same ssh command as `quarantine repo use-deploy-key`: only this key,
    # only GitHub's pinned host keys. Paths were checked above, so they need
    # no quoting inside it.
    local known_hosts="${QUARANTINE_KEYS_DIR}/known_hosts" ssh_cmd
    ssh_cmd="ssh -i ${QUARANTINE_DEPLOY_KEY} -o IdentitiesOnly=yes -o UserKnownHostsFile=${known_hosts} -o StrictHostKeyChecking=yes"
    mkdir -p "$QUARANTINE_KEYS_DIR"
    install_known_hosts > "$known_hosts"
    chmod 644 "$known_hosts"
    log "cloning ${url} to ${dir} with the deploy key"
    mkdir -p "$(dirname "$dir")"
    GIT_SSH_COMMAND="$ssh_cmd" git clone "$@" "$url" "$dir"
    git -C "$dir" config core.sshCommand "$ssh_cmd"
  else
    log "cloning ${url} to ${dir}"
    mkdir -p "$(dirname "$dir")"
    git clone "$@" "$url" "$dir"
  fi
}

# install_fork — core and org in one checkout at QUARANTINE_INSTALL_DIR.
install_fork() {
  install_clone "$QUARANTINE_REPO_URL" "$QUARANTINE_INSTALL_DIR" --depth 1
  chmod +x "${QUARANTINE_INSTALL_DIR}/bin/quarantine"
  ln -sf "${QUARANTINE_INSTALL_DIR}/bin/quarantine" "$QUARANTINE_BIN_LINK"
  log "installed. Next: quarantine init"
}

# install_check_config — the pinned layout never takes over a server that
# already uses repo: (the fork layout); that has its own command.
install_check_config() {
  [[ -f "$QUARANTINE_CONFIG_FILE" ]] || return 0
  if grep -qE '^repo:' "$QUARANTINE_CONFIG_FILE"; then
    die "${QUARANTINE_CONFIG_FILE} has repo: (one checkout with core and org). Move this server with 'quarantine migrate-to-pinned' instead"
  fi
}

# install_pin_value <file> <key> — one value of the core pin, or "".
install_pin_value() {
  local v
  v="$(yq ".core.$2 // \"\"" "$1")" || die "could not read $1"
  printf '%s\n' "$v"
}

# install_core <source> <version> <commit> — puts core release <version>
# at core/<version> and, on a new server, points core/current at it.
# This script has no core yet, so it first clones the release to a
# temporary folder, checks its commit, and uses that copy's
# lib/coreinstall.sh to fetch it the same way `quarantine deploy` does.
install_core() {
  local src="$1" version="$2" commit="$3" dir head tmp
  dir="${QUARANTINE_ROOT}/core/${version}"
  if [[ -e "$dir" ]]; then
    # Used only if it is a clean clone at the pinned commit, the same check
    # `quarantine deploy` makes (core_folder_ok says why when it is not).
    # shellcheck source=/dev/null
    (
      source "${dir}/lib/common.sh"
      source "${dir}/lib/coreinstall.sh"
      core_folder_ok "$dir" "$commit"
    ) || die "cannot use ${dir} for core ${version}; remove that folder and run this again"
    log "core ${version} is already at ${dir}"
  else
    tmp="$(mktemp -d)"
    log "fetching core ${version} from ${src}"
    if ! git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v${version}" "$src" "${tmp}/core"; then
      rm -rf "$tmp"
      die "could not fetch tag v${version} from ${src}"
    fi
    head="$(git -C "${tmp}/core" rev-parse HEAD)"
    if [[ "$head" != "$commit" ]]; then
      rm -rf "$tmp"
      die "tag v${version} at ${src} is commit ${head}, but the org pins ${commit}; refusing (was the tag moved?)"
    fi
    # A subshell, so the sourced helpers stay out of this script.
    # shellcheck source=/dev/null
    if ! (
      source "${tmp}/core/lib/common.sh"
      source "${tmp}/core/lib/coreinstall.sh"
      core_fetch "$src" "$version" "$commit" "$dir"
    ); then
      rm -rf "$tmp"
      die "could not fetch core ${version}"
    fi
    rm -rf "$tmp"
  fi
  if [[ ! -L "${QUARANTINE_ROOT}/core/current" ]]; then
    # shellcheck source=/dev/null
    (
      source "${dir}/lib/common.sh"
      source "${dir}/lib/coreinstall.sh"
      core_switch "$version"
    ) || die "could not point ${QUARANTINE_ROOT}/core/current at ${version}"
    log "core/current -> ${version}"
  fi
}

# install_pinned — org at QUARANTINE_ROOT/org, its pinned core release
# under QUARANTINE_ROOT/core, and org: in the server config.
install_pinned() {
  local org="${QUARANTINE_ROOT}/org" pin version commit src
  install_check_config
  install_clone "$QUARANTINE_ORG_URL" "$org"

  pin="${org}/quarantine.yaml"
  [[ -f "$pin" ]] || die "no quarantine.yaml in ${QUARANTINE_ORG_URL}: the org must pin a core release (core.version, core.commit)"
  version="$(install_pin_value "$pin" version)"
  commit="$(install_pin_value "$pin" commit)"
  src="$(install_pin_value "$pin" source)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "core.version '${version}' in ${pin} must look like 1.8.0 (no 'v')"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] \
    || die "core.commit '${commit}' in ${pin} must be 40 hex characters"
  src="${src:-https://github.com/QuarantineAl/platform.git}"

  install_core "$src" "$version" "$commit"
  ln -sfn "${QUARANTINE_ROOT}/core/current/bin/quarantine" "$QUARANTINE_BIN_LINK"
  log "${QUARANTINE_BIN_LINK} -> ${QUARANTINE_ROOT}/core/current/bin/quarantine"

  if [[ ! -f "$QUARANTINE_CONFIG_FILE" ]]; then
    mkdir -p "$(dirname "$QUARANTINE_CONFIG_FILE")"
    (umask 077 && printf 'org: %s\n' "$org" > "$QUARANTINE_CONFIG_FILE")
    log "wrote ${QUARANTINE_CONFIG_FILE} (org: ${org})"
  fi
  log "installed core ${version} for ${org}. Next: quarantine init"
}

# install_newest <url> — the newest release there, as X.Y.Z.
install_newest() {
  git ls-remote --tags "$1" 'v*' | sed -n 's#.*refs/tags/v\([0-9]*\.[0-9]*\.[0-9]*\)$#\1#p' \
    | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}

# install_setup — an empty server for a new organization.
install_setup() {
  local commit terminal="${QUARANTINE_SETUP_IN:-/dev/tty}"
  local -a joins=(${SETUP_JOIN:+--join "$SETUP_JOIN"} ${SETUP_DOMAIN:+--domain "$SETUP_DOMAIN"})
  { : < "$terminal"; } 2>/dev/null || die "--setup asks questions, so it needs a terminal (with ssh and a command: ssh -t)"
  if [[ -f "${QUARANTINE_ROOT}/setup.json" ]]; then
    # It began before: go on with the release it began with.
    exec "$QUARANTINE_BIN_LINK" setup ${SETUP_ENV:+--env "$SETUP_ENV"} "${joins[@]}" < /dev/null
  fi
  [[ ! -e "$QUARANTINE_CONFIG_FILE" && ! -e "${QUARANTINE_ROOT}/org" && ! -e "${QUARANTINE_ROOT}/repo" ]] \
    || die "this server is already in use (${QUARANTINE_ROOT} has files); --setup is only for an empty one, and nothing was changed"
  install_check_host || die "fix this first, then run it again; nothing was changed"

  install_deps
  [[ -n "$SETUP_VERSION" ]] || SETUP_VERSION="$(install_newest "$QUARANTINE_REPO_URL")" || die "could not read the releases of ${QUARANTINE_REPO_URL}"
  # The commit an annotated tag points at is listed under the name with ^{}.
  commit="$(git ls-remote --tags "$QUARANTINE_REPO_URL" "refs/tags/v${SETUP_VERSION}" "refs/tags/v${SETUP_VERSION}^{}" | awk 'END { print $1 }')"
  [[ -n "$commit" ]] || die "there is no release v${SETUP_VERSION} at ${QUARANTINE_REPO_URL}"
  # Left by a run that stopped before setup began.
  rm -f "${QUARANTINE_ROOT}/core/current"
  install_core "$QUARANTINE_REPO_URL" "$SETUP_VERSION" "$commit"
  ln -sfn "${QUARANTINE_ROOT}/core/current/bin/quarantine" "$QUARANTINE_BIN_LINK"
  export QUARANTINE_HOST_CHECKED=1
  exec "$QUARANTINE_BIN_LINK" setup --env "${SETUP_ENV:-prod}" "${joins[@]}" < /dev/null
}

main() {
  install_parse_args "$@"
  [[ "$(id -u)" -eq 0 ]] || die "must run as root — curl ... | sudo bash"
  command -v apt-get >/dev/null 2>&1 \
    || die "this installer supports Debian/Ubuntu (apt-get) only — see docs/site/guides/environments/new-environment.md for other distros"

  if [[ -n "$SETUP" ]]; then
    install_setup
    return
  fi

  # Check everything that can be checked before installing anything.
  if [[ -n "$QUARANTINE_DEPLOY_KEY" ]]; then
    if [[ -n "$QUARANTINE_ORG_URL" ]]; then
      install_check_ssh_url "$QUARANTINE_ORG_URL" "the org address (--org or QUARANTINE_ORG_URL)"
    else
      install_check_ssh_url "$QUARANTINE_REPO_URL"
    fi
    # known_hosts goes into core.sshCommand unquoted too.
    [[ "$QUARANTINE_KEYS_DIR" =~ ^/[A-Za-z0-9._/-]+$ && "$QUARANTINE_KEYS_DIR" != *..* ]] \
      || die "QUARANTINE_KEYS_DIR must be an absolute path using only letters, digits and . _ / -: '${QUARANTINE_KEYS_DIR}'"
    install_check_deploy_key "$QUARANTINE_DEPLOY_KEY"
  fi
  [[ -z "$QUARANTINE_ORG_URL" ]] || install_check_config

  install_deps
  if [[ -n "$QUARANTINE_ORG_URL" ]]; then
    install_pinned
  else
    install_fork
  fi
}

# Runs main, except when a test sources this file to call its functions.
# (Piped into bash, `return` fails at the top level, so main runs.)
if ! (return 0 2>/dev/null); then
  main "$@"
fi
