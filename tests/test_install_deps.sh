#!/usr/bin/env bash
# scripts/install-deps.sh and lib/versions.sh. curl, install and sudo are
# stubs on a temp PATH, so nothing is downloaded or installed for real.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
script="$root/scripts/install-deps.sh"

# lib/versions.sh can be sourced on its own and sets every pin.
(
  set -u
  # shellcheck source=../lib/versions.sh
  source "$root/lib/versions.sh"
  for v in SOPS_VERSION YQ_VERSION AGE_VERSION; do
    [[ "${!v}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "$v is x.y.z (got '${!v}')"
  done
  for tool in SOPS YQ AGE; do
    for arch in AMD64 ARM64; do
      v="${tool}_SHA256_${arch}"
      [[ "${!v}" =~ ^[0-9a-f]{64}$ ]] || fail "$v is a SHA-256 (got '${!v}')"
    done
  done
)

# install.sh runs before the repo is cloned (curl | sudo bash), so it can
# not source lib/versions.sh and keeps its own copy of the sops and yq pins.
# The two copies must match.
pin_in() { sed -n "s/^$2=\"\(.*\)\"\$/\1/p" "$1"; }
for v in SOPS_VERSION YQ_VERSION SOPS_SHA256_AMD64 SOPS_SHA256_ARM64 YQ_SHA256_AMD64 YQ_SHA256_ARM64; do
  want="$(pin_in "$root/lib/versions.sh" "$v")"
  [[ -n "$want" ]] || fail "lib/versions.sh sets $v"
  assert_eq "$want" "$(pin_in "$root/install.sh" "$v")" "install.sh's $v matches lib/versions.sh"
done

# Pinned versions, read the same way as above, for the fake tools below.
sops_v="$(pin_in "$root/lib/versions.sh" SOPS_VERSION)"
yq_v="$(pin_in "$root/lib/versions.sh" YQ_VERSION)"
age_v="$(pin_in "$root/lib/versions.sh" AGE_VERSION)"

# setup: a fresh stub PATH, call log and bin dir. Sets $stubs $log $bin.
setup() {
  local dir
  dir="$(mktemp -d "$HARNESS_TMP/deps.XXXXXX")"
  stubs="$dir/stubs" log="$dir/calls.log" bin="$dir/bin"
  mkdir -p "$stubs" "$bin"
  : > "$log"
  # curl: log the call and write a file that matches no checksum.
  cat > "$stubs/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "$log"
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == -o ]]; then echo "not the real file" > "\$2"; shift; fi
  shift
done
EOF
  printf '#!/usr/bin/env bash\necho "install $*" >> "%s"\n' "$log" > "$stubs/install"
  printf '#!/usr/bin/env bash\necho "sudo $*" >> "%s"\n' "$log" > "$stubs/sudo"
  chmod +x "$stubs"/*
}

# fake_tool <name> <version line>: a tool in $bin that prints that line.
fake_tool() {
  printf '#!/usr/bin/env bash\necho "%s"\n' "$2" > "$bin/$1"
  chmod +x "$bin/$1"
}

run_deps() {
  PATH="$stubs:$PATH" QUARANTINE_DEPS_BIN_DIR="$bin" bash "$script" 2>&1
}

# Nothing installed yet, every download is bad: stops at sops, installs nothing.
setup
out="$(run_deps)" && fail "a bad sops download fails the script"
assert_contains "$out" "sops: checksum mismatch" "the error names the tool and says why"
assert_contains "$(cat "$log")" "curl" "sops was downloaded"
# A stalled download must not hold the deploy lock until the job's limit.
assert_contains "$(cat "$log")" "--connect-timeout 20 --max-time 300 --retry 3 --retry-max-time 300" "downloads have timeouts, retries included"
grep -qE '^(install|sudo) ' "$log" && fail "nothing is installed after a bad download"

# sops is fine, yq's download is bad: names yq, and installs nothing at all.
setup
fake_tool sops "sops $sops_v (latest)"
out="$(run_deps)" && fail "a bad yq download fails the script"
assert_contains "$out" "yq: checksum mismatch" "the error names yq"
grep -q 'sops-v' "$log" && fail "sops at the pinned version is not downloaded"
grep -qE '^(install|sudo) ' "$log" && fail "nothing is installed after a bad yq download"

# sops downloads and passes its check, then yq's is bad: sops is not
# installed either. A sha256sum stub gives the file named sops its pinned
# checksum and everything else a wrong one.
setup
case "$(uname -m)" in x86_64) sops_sha_var=SOPS_SHA256_AMD64 ;; *) sops_sha_var=SOPS_SHA256_ARM64 ;; esac
cat > "$stubs/sha256sum" <<EOF
#!/usr/bin/env bash
if [[ "\$(basename "\$1")" == sops ]]; then echo "$(pin_in "$root/lib/versions.sh" "$sops_sha_var")  \$1"; else echo "0  \$1"; fi
EOF
chmod +x "$stubs/sha256sum"
out="$(run_deps)" && fail "a bad yq download after a good sops one fails the script"
assert_contains "$out" "yq: checksum mismatch" "the error names yq, not sops"
grep -q 'sops-v' "$log" || fail "sops was downloaded and checked first"
grep -qE '^(install|sudo) ' "$log" && fail "a good sops is not installed when yq is bad"

# sops and yq fine, age's download is bad: names age.
setup
fake_tool sops "sops $sops_v (latest)"
fake_tool yq "yq (https://github.com/mikefarah/yq/) version v$yq_v"
out="$(run_deps)" && fail "a bad age download fails the script"
assert_contains "$out" "age: checksum mismatch" "the error names age"
grep -qE '^(install|sudo) ' "$log" && fail "nothing is installed after a bad age download"

# Everything at the pinned version: no download, no install.
setup
fake_tool sops "sops $sops_v (latest)"
fake_tool yq "yq (https://github.com/mikefarah/yq/) version v$yq_v"
fake_tool age "v$age_v"
fake_tool age-keygen "v$age_v"
out="$(run_deps)" || fail "all tools pinned: the script succeeds ($out)"
assert_eq "" "$(cat "$log")" "all tools pinned: nothing downloaded or installed"

# An older sops is replaced: it is downloaded.
setup
fake_tool sops "sops 3.0.0 (latest)"
fake_tool yq "yq (https://github.com/mikefarah/yq/) version v$yq_v"
fake_tool age "v$age_v"
fake_tool age-keygen "v$age_v"
run_deps >/dev/null && fail "the stub sops download is bad, so this fails"
assert_contains "$(cat "$log")" "sops-v$sops_v" "an older sops is downloaded again"

# age is there but age-keygen is not: age is downloaded (both come in one file).
setup
fake_tool sops "sops $sops_v (latest)"
fake_tool yq "yq (https://github.com/mikefarah/yq/) version v$yq_v"
fake_tool age "v$age_v"
run_deps >/dev/null
assert_contains "$(cat "$log")" "age-v$age_v" "a missing age-keygen means age is downloaded"
