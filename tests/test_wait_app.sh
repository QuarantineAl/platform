# shellcheck shell=bash disable=SC2034
# After a change from the panel, `quarantine start` waits for that app and
# fails when it does not stay up (wait_app). A fake docker says, for each
# look, what state the app's containers are in; no real time passes.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
declare -F wait_app >/dev/null || fail "wait_app not found in lib/common.sh"

states="$HARNESS_TMP/wait"; mkdir -p "$states"
sleep() { :; }
# <state> <health> <exit code> <restart policy> <started at>: one line of
# $states/<service> for each look; the last line stays.
docker() {
  local svc file line
  case "$1" in
    ps) svc="$(sed -E 's/.*service=([a-z0-9-]+).*/\1/' <<<"$*")"
        [[ ! -s "$states/$svc" ]] || echo "$svc" ;;
    inspect) file="$states/${!#}"; line="$(head -n 1 "$file")"
        [[ "$(wc -l < "$file")" -le 1 ]] || { tail -n +2 "$file" > "$file.new"; mv "$file.new" "$file"; }
        echo "$line" ;;
  esac
}
app() { local svc="$1"; shift; printf '%s\n' "$@" > "$states/$svc"; }
wait_kuma() { out="$( (wait_app dev kuma web proxy) 2>&1)"; }

app proxy "running none 0 unless-stopped T1"

app web "running starting 0 unless-stopped T1" "running healthy 0 unless-stopped T1"
wait_kuma || fail "a healthy app passes: $out"

app web "running none 0 unless-stopped T1"
wait_kuma || fail "an app without a health check passes when it stays up: $out"

# It exits at once and Docker starts it again and again. Each time it looks
# as if it runs.
: > "$states/web"
for i in $(seq 200); do echo "running none 0 unless-stopped T$i"; done > "$states/web"
wait_kuma && fail "an app that keeps restarting must fail"
assert_contains "$out" "kuma does not stay up" "it names the app"
assert_contains "$out" "docker logs web" "and says where to look"

app web "restarting starting 0 unless-stopped T1"
wait_kuma && fail "a restarting app must fail"

: > "$states/web"
for i in $(seq 200); do echo "running starting 0 unless-stopped T$i"; done > "$states/web"
wait_kuma && fail "restarting before its first health check must fail"

app web "running unhealthy 0 unless-stopped T1"
wait_kuma && fail "an unhealthy app must fail"

app web "exited none 1 unless-stopped T1"
wait_kuma && fail "a stopped app must fail"

rm "$states/web"
wait_kuma && fail "a missing container must fail"

# Its first starts fail while a database comes up, then it is fine.
app web "restarting starting 1 unless-stopped T1" "running starting 0 unless-stopped T2" "running healthy 0 unless-stopped T2"
wait_kuma || fail "an app that recovers passes: $out"

# Going back in the middle of a long data update could break the data.
app web "running starting 0 unless-stopped T1"
wait_kuma || fail "an app that is still starting is left alone: $out"
assert_contains "$out" "still starting" "but it says so"

# A container that does one job and ends.
app web "exited none 0 no T1"
wait_kuma || fail "a finished job passes: $out"

out="$( (wait_app dev kuma) 2>&1)" || fail "no services: $out"
assert_contains "$out" "can't tell" "an app without services is not called up"

# --- where it is used -------------------------------------------------------
# shellcheck disable=SC2016 # the text itself
start="$(sed -n '/^cmd_start() {/,/^}/p' "$root/bin/quarantine")"
assert_contains "$start" 'wait_app "$env" "$QUARANTINE_WAIT_FOR_APP" "${app_services[@]}"' "start waits for the app that changed"
