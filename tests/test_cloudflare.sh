#!/usr/bin/env bash
# Tests for lib/cloudflare.sh: setup finds the zone, shows what it would add,
# adds only what is new, and never changes a record that exists.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/setup_fakes.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/cloudflare.sh"
# shellcheck disable=SC2034  # read by lib/cloudflare.sh
CF_TOKEN="$GOOD_TOKEN" ip=203.0.113.10 d=qualisoft.example

plan() { : > "$CF_RECORDS"; while [[ $# -gt 0 ]]; do local r; IFS=' ' read -r -a r <<< "$1"; record "${r[@]}"; shift; done; cf_plan zone1 "$d" "$ip"; }
tab=$'\t'

# --- the zone ----------------------------------------------------------------
assert_eq zone1 "$(cf_zone "$d")" "the domain itself"
assert_eq zone1 "$(cf_zone dev.eu.$d)" "a name inside the domain"
cf_zone other.example >/dev/null 2>&1; assert_eq 1 $? "a domain this token can't see"
FAKE_CF=down cf_zone "$d" >/dev/null 2>&1; assert_eq 2 $? "Cloudflare doesn't answer"
CF_TOKEN=wrong-token-0123456789abcdef cf_zone "$d" >/dev/null 2>&1; assert_eq 3 $? "a wrong token"
: > "$CALLS"
CF_TOKEN=$'evil"\nurl = "https://x' cf_zone "$d" >/dev/null 2>&1; assert_eq 3 $? "not a token at all"
assert_eq "" "$(cat "$CALLS")" "an odd token is never sent"

# --- the plan ----------------------------------------------------------------
assert_eq "new$tab$d$tab
new$tab*.$d$tab" "$(plan)" "an empty zone"
assert_eq "same$tab$d$tab
new$tab*.$d$tab" "$(plan "A $d $ip" "TXT $d v=spf1")" "already right; other types don't matter"
assert_contains "$(plan "A $d 198.51.100.7")" "other$tab$d${tab}A 198.51.100.7" "another server"
assert_contains "$(plan "A $d $ip" "AAAA $d 2001:db8::1")" "other$tab$d${tab}A $ip, AAAA 2001:db8::1" "an IPv6 address beside it"
assert_contains "$(plan "CNAME *.$d host.example.net")" "other$tab*.$d${tab}CNAME host.example.net" "an alias on the wildcard"
assert_contains "$(plan "A *.$d $ip true")" "other$tab*.$d${tab}A $ip (behind Cloudflare's proxy)" "proxied"
assert_contains "$(plan "A auth.$d 198.51.100.7")" "other${tab}auth.$d${tab}A 198.51.100.7" "a record that wins over the wildcard"
FAKE_CF=down cf_plan zone1 "$d" "$ip" >/dev/null 2>&1 && fail "a plan without an answer"

# --- adding ------------------------------------------------------------------
p="$(plan "TXT $d v=spf1")"
cf_apply zone1 "$d" "$ip" <<< "$p" 2>/dev/null || fail "apply"
assert_eq 2 "$(grep -c '"type":"A"' "$CF_RECORDS")" "both added"
assert_eq 2 "$(grep -c "\"content\":\"$ip\",\"proxied\":false" "$CF_RECORDS")" "to this server, DNS only"
assert_eq "same same" "$(cf_plan zone1 "$d" "$ip" | cut -f1 | xargs)" "then there is nothing left to do"

p="$(plan "A $d 198.51.100.7")"; before="$(cat "$CF_RECORDS")"
cf_apply zone1 "$d" "$ip" <<< "$p" 2>/dev/null && fail "applied over someone's record"
assert_eq "$before" "$(cat "$CF_RECORDS")" "nothing was added"

p="$(plan)"
out="$(FAKE_CF=readonly cf_apply zone1 "$d" "$ip" <<< "$p" 2>&1)"; assert_eq 3 $? "a token that may only read"
assert_contains "$out" "Zone → DNS → Edit" "names the missing right"
# Nothing to add: the right to edit is still needed, for the certificates.
p="$(plan "A $d $ip" "A *.$d $ip")"; before="$(cat "$CF_RECORDS")"
FAKE_CF=readonly cf_apply zone1 "$d" "$ip" <<< "$p" >/dev/null 2>&1; assert_eq 3 $? "read-only, nothing to add"
cf_apply zone1 "$d" "$ip" <<< "$p" 2>/dev/null || fail "nothing to add"
assert_eq "$before" "$(cat "$CF_RECORDS")" "the test record is gone again"

# One that stayed after a broken connection is no reason to doubt the token.
tests="$(grep -o '"content":"[^ ]*test[^ ]*' "$CALLS" | sort -u | wc -l)"
(( tests >= 2 )) || fail "each test record must be another one"

! grep -q "$GOOD_TOKEN" "$CALLS" || fail "the token was an argument"
