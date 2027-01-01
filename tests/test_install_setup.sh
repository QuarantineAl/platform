#!/usr/bin/env bash
# install.sh --setup: checks the server before it changes anything, installs
# the newest release and hands over to `quarantine setup`.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c user.name=t -c user.email=t@example.test -c advice.detachedHead=false "$@" >/dev/null 2>&1; }

# The core's repository: 1.9.0, 1.10.0 (the newest) and a tag that is not a release.
work="$base/work"; g init "$work"; mkdir -p "$work/bin"; cp -R "$root/lib" "$work/lib"
for v in 1.9.0 1.10.0; do
  printf '#!/usr/bin/env bash\necho "core %s: $* checked=${QUARANTINE_HOST_CHECKED:-}"; [[ -t 0 ]] || ! IFS= read -r x || echo "stdin has: $x"\n' "$v" > "$work/bin/quarantine"
  chmod +x "$work/bin/quarantine"; echo "$v" > "$work/VERSION"
  g -C "$work" add -A; g -C "$work" commit -m "$v"; g -C "$work" tag -a "v$v" -m "v$v"
done
g -C "$work" tag v2.0.0-rc1
g clone --bare "$work" "$base/core.git"

# A made-up server: FAKE_* change what its commands say.
stubs="$base/stubs"; mkdir -p "$stubs"
printf '#!/usr/bin/env bash\necho "${FAKE_UID:-0}"\n' > "$stubs/id"
printf '#!/usr/bin/env bash\necho "${FAKE_ARCH:-x86_64}"\n' > "$stubs/uname"
printf '#!/usr/bin/env bash\necho changed > "$MARK"\n' > "$stubs/apt-get"
printf '#!/usr/bin/env bash\necho "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "/dev/x 1 1 ${FAKE_FREE_KB:-90000000} 1%% /"\n' > "$stubs/df"
printf '#!/usr/bin/env bash\nfor p in ${FAKE_PORTS:-22}; do echo "LISTEN 0 4096 *:$p *:*"; done\n' > "$stubs/ss"
chmod +x "$stubs"/*
host() { # <os id> <version> <memory kB>
  h="$(mktemp -d "$base/host.XXXXXX")"; mkdir -p "$h/etc" "$h/proc"
  printf 'ID=%s\nVERSION_ID="%s"\nPRETTY_NAME="%s %s"\n' "$1" "$2" "$1" "$2" > "$h/etc/os-release"
  printf 'MemTotal: %s kB\n' "$3" > "$h/proc/meminfo"
  export QUARANTINE_HOST_ROOT="$h" MARK="$h/changed"
}
check() { rc=0; out="$( (export PATH="$stubs:$PATH"; source "$root/install.sh"; install_check_host) 2>&1)" || rc=$?; }

# --- the server --------------------------------------------------------------
host ubuntu 24.04 8000000; check
assert_eq 0 "$rc" "a good server: $out"
assert_contains "$out" "ubuntu 24.04" "names the system"
assert_contains "$out" "ports 80 and 443" "names the ports"
host debian 12 3900000; check; assert_eq 0 "$rc" "Debian, with what a 4 GB machine reports: $out"
host fedora 41 8000000; check; assert_eq 1 "$rc" "another system"; assert_contains "$out" "Debian or Ubuntu" "which ones"
host ubuntu 24.04 1900000; check; assert_eq 1 "$rc" "2 GB"; assert_contains "$out" "4 GB" "how much memory"
host ubuntu 24.04 8000000
FAKE_ARCH=riscv64 check; assert_eq 1 "$rc" "another processor"
FAKE_FREE_KB=9000000 check; assert_eq 1 "$rc" "a small disk"; assert_contains "$out" "30 GB" "how much disk"
FAKE_PORTS="22 443" check; assert_eq 1 "$rc" "a port in use"; assert_contains "$out" "443" "which port"
FAKE_PORTS=8080 check; assert_eq 0 "$rc" "8080 is not 80"
host fedora 41 1900000
FAKE_FREE_KB=9000000 FAKE_PORTS=80 check; assert_eq 4 "$(grep -c '✗' <<< "$out")" "all problems at once"

# --- the run -----------------------------------------------------------------
# run <args...> — on a new server folder unless KEEP=1; the terminal is a file.
run() {
  [[ -n "${KEEP:-}" ]] || { export QUARANTINE_ROOT; QUARANTINE_ROOT="$(mktemp -d "$base/srv.XXXXXX")"; }
  export QUARANTINE_BIN_LINK="$QUARANTINE_ROOT/bin/quarantine" QUARANTINE_REPO_URL="file://$base/core.git" QUARANTINE_SETUP_IN="${TTY_FILE-/dev/null}"
  mkdir -p "$QUARANTINE_ROOT/bin"
  rc=0
  out="$( (export PATH="$stubs:$PATH"; source "$root/install.sh"; install_deps() { echo deps; }; main "$@") 2>&1 < /dev/null)" || rc=$?
}
host ubuntu 24.04 8000000
run --setup
assert_eq 0 "$rc" "installs: $out"
assert_contains "$out" "core 1.10.0: setup --env prod checked=1" "the newest release, and hands over"
assert_eq 1.10.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "current"
run --setup --version 1.9.0 --env dev
assert_contains "$out" "core 1.9.0: setup --env dev" "a version of your choice"
run --setup --version 9.9.9; assert_eq 1 "$rc" "no such release"; assert_contains "$out" "v9.9.9" "names it"
run --setup --env staging; assert_eq 1 "$rc" "another name"
run --version 1.9.0; assert_eq 1 "$rc" "--version alone"
run --setup --org git@github.com:QualiSoft/platform.git; assert_eq 1 "$rc" "not both"

# A second server: the panel's page shows this command.
up=https://panel.qualisoft.example
run --setup --join "$up" --domain dev.qualisoft.example
assert_contains "$out" "core 1.10.0: setup --env dev --join $up --domain dev.qualisoft.example checked=1" "a second server is dev: $out"
for args in "--join $up" "--setup --join http://panel.x.example" "--setup --join $up --env prod" "--setup --domain a;b" "--setup --join $up --version 1.40.0"; do
  # shellcheck disable=SC2086 # words on purpose
  run $args; assert_eq "1 0" "$rc $(grep -c '^deps' <<< "$out")" "refused: $args"
done
assert_contains "$out" "1.41.0" "says which release can"

# Going on after a problem: the release stays the one it began with.
run --setup --version 1.9.0; echo '{"step":"key"}' > "$QUARANTINE_ROOT/setup.json"
KEEP=1 run --setup
assert_contains "$out" "core 1.9.0: setup" "keeps its release"
assert_eq 0 "$(grep -c '^deps' <<< "$out")" "installs nothing again"

# Nothing is installed where it must not run.
run --setup; echo 'org: /x' > "$QUARANTINE_ROOT/quarantine.yaml"; KEEP=1 run --setup
assert_eq "1 0" "$rc $(grep -c '^deps' <<< "$out")" "a server in use"; assert_contains "$out" "in use" "why"
host ubuntu 24.04 1900000; run --setup; assert_eq "1 0" "$rc $(grep -c '^deps' <<< "$out")" "a server that is too small"
host ubuntu 24.04 8000000; TTY_FILE=/no/such/tty run --setup; assert_eq "1 0" "$rc $(grep -c '^deps' <<< "$out")" "no terminal"
FAKE_UID=1000 run --setup; assert_eq 1 "$rc" "not root"

# Docker's own installer prints pages of text. In setup they go to the log.
docker_says() { # <--setup or ""> <script>
  QUARANTINE_ROOT="$(mktemp -d "$base/srv.XXXXXX")"; rc=0
  says="$2"
  out="$( (source "$root/install.sh"; SETUP="$1"; curl() { echo "$says"; }; install_docker) 2>&1)" || rc=$?
}
docker_says 1 'echo pages of text'
assert_eq "0 pages of text" "$rc $(cat "$QUARANTINE_ROOT/setup.log")" "in the log"
assert_eq 0 "$(grep -c pages <<< "$out")" "and not in the terminal"
docker_says 1 'echo no space left >&2; exit 3'
assert_eq 1 "$rc" "it failed"; assert_contains "$out" "no space left" "and the terminal says why"
docker_says "" 'echo pages of text'; assert_contains "$out" "pages of text" "without --setup as before"

# A new server is often still updating itself, and holds the lock of apt.
apt_says() { # <how often it is locked> <what it says>
  export LOCKS="$base/locks"; echo "$1" > "$LOCKS"; rc=0
  cat > "$stubs/apt-get" <<A
#!/usr/bin/env bash
n="\$(cat "\$LOCKS")"; echo \$((n - 1)) > "\$LOCKS"
(( n <= 0 )) || { echo "E: $2" >&2; exit 100; }
A
  out="$( (export PATH="$stubs:$PATH"; source "$root/install.sh"; sleep() { :; }; apt_update) 2>&1)" || rc=$?
}
apt_says 2 "Could not get lock /var/lib/apt/lists/lock. It is held by process 812 (apt-get)"
assert_eq 0 "$rc" "waits for it: $out"; assert_contains "$out" "updating itself" "and says so"
apt_says 999 "Could not get lock /var/lib/apt/lists/lock"; assert_eq 1 "$rc" "not for ever"
apt_says 1 "The repository has no Release file"; assert_eq 1 "$rc" "something else"; assert_contains "$out" "no Release file" "is shown"

# --- curl … | bash, in a real terminal ----------------------------------------
# stdin is the script itself; the next command must not read the rest of it.
if command -v python3 >/dev/null; then
  export QUARANTINE_ROOT; QUARANTINE_ROOT="$(mktemp -d "$base/srv.XXXXXX")"
  export QUARANTINE_BIN_LINK="$QUARANTINE_ROOT/bin/quarantine"; mkdir -p "$QUARANTINE_ROOT/bin"; unset QUARANTINE_SETUP_IN
  sed 's/^  install_deps$/  :/' "$root/install.sh" > "$base/install.sh"
  out="$(PATH="$stubs:$PATH" python3 -c 'import pty, sys; sys.exit(pty.spawn(["bash", "-c", sys.argv[1]]) >> 8)' "cat $base/install.sh | bash -s -- --setup" 2>&1)" || fail "piped: $out"
  assert_contains "$out" "core 1.10.0: setup --env prod" "works through a pipe"
  assert_eq 0 "$(grep -c 'stdin has' <<< "$out")" "the script is not read as answers"
fi
