#!/usr/bin/env bash
# scripts/install-deps.sh — install the pinned sops, yq and age.
#
# Usage: scripts/install-deps.sh
#
# bin/quarantine needs these tools. install.sh puts them on a server; this
# script is for places install.sh does not reach, mainly the deploy job,
# which runs in a fresh runner container that does not have them.
#
# Versions and SHA-256 checksums come from lib/versions.sh. Every download
# is checked first, and nothing is installed unless all of them pass. A
# tool already at the pinned version is left alone.
#
# Installs into /usr/local/bin (set QUARANTINE_DEPS_BIN_DIR to change it),
# using sudo when not run as root. Linux on amd64 or arm64 only.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/versions.sh
source "${SCRIPT_DIR}/../lib/versions.sh"

die() {
  echo "install-deps: $*" >&2
  exit 1
}

bin_dir="${QUARANTINE_DEPS_BIN_DIR:-/usr/local/bin}"

case "$(uname -m)" in
  x86_64) arch=AMD64 ;;
  aarch64 | arm64) arch=ARM64 ;;
  *) die "unsupported architecture: $(uname -m) (only x86_64 and arm64)" ;;
esac
dl_arch="${arch,,}"

as_root=()
[[ "$(id -u)" -eq 0 ]] || as_root=(sudo)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# has_version <file> <version>: true when <file> runs and its --version
# output has <version> (with or without a leading v) as a whole word.
has_version() {
  local out
  [[ -x "$1" ]] || return 1
  out="$("$1" --version 2>/dev/null)" || return 1
  [[ " $out " =~ [[:space:]v]"$2"[[:space:]] ]]
}

# fetch <tool> <url> <expected_sha256> <dest>: download and check one file.
fetch() {
  local tool="$1" url="$2" expected="$3" dest="$4" actual
  echo "install-deps: downloading ${tool} from ${url}"
  # Timeouts, so a stalled download cannot hold the deploy lock for long:
  # no new try starts after 5 minutes, so one tool takes 10 at most.
  curl -fsSL --connect-timeout 20 --max-time 300 --retry 3 --retry-max-time 300 -o "$dest" "$url" || die "${tool}: download failed: ${url}"
  actual="$(sha256sum "$dest" | awk '{print $1}')"
  [[ "$actual" == "$expected" ]] \
    || die "${tool}: checksum mismatch for ${url}: expected ${expected}, got ${actual}; nothing was installed"
}

# Files in $work to install, by name.
to_install=()

if has_version "$bin_dir/sops" "$SOPS_VERSION"; then
  echo "install-deps: sops ${SOPS_VERSION} is already installed"
else
  sha_var="SOPS_SHA256_${arch}"
  fetch sops \
    "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.${dl_arch}" \
    "${!sha_var}" "$work/sops"
  to_install+=(sops)
fi

if has_version "$bin_dir/yq" "$YQ_VERSION"; then
  echo "install-deps: yq ${YQ_VERSION} is already installed"
else
  sha_var="YQ_SHA256_${arch}"
  fetch yq \
    "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_${dl_arch}" \
    "${!sha_var}" "$work/yq"
  to_install+=(yq)
fi

# age and age-keygen come in one tarball.
if has_version "$bin_dir/age" "$AGE_VERSION" && has_version "$bin_dir/age-keygen" "$AGE_VERSION"; then
  echo "install-deps: age ${AGE_VERSION} is already installed"
else
  sha_var="AGE_SHA256_${arch}"
  fetch age \
    "https://github.com/FiloSottile/age/releases/download/v${AGE_VERSION}/age-v${AGE_VERSION}-linux-${dl_arch}.tar.gz" \
    "${!sha_var}" "$work/age.tar.gz"
  mkdir "$work/age-tar"
  tar -xzf "$work/age.tar.gz" -C "$work/age-tar"
  mv "$work/age-tar/age/age" "$work/age-tar/age/age-keygen" "$work/"
  to_install+=(age age-keygen)
fi

for name in "${to_install[@]}"; do
  "${as_root[@]}" install -m 0755 "$work/$name" "$bin_dir/$name"
  echo "install-deps: installed ${bin_dir}/${name}"
done
