# shellcheck shell=bash
# Shared fakes for the setup tests: source it after helpers.sh.
#
# A fake curl plays Cloudflare: its records are in $CF_RECORDS (one JSON
# object per line), every call is logged to $CALLS (arguments only, as `ps`
# would show them). FAKE_CF: down, refused, readonly. FAKE_IP: this server's
# address.
fakes="$HARNESS_TMP/fakes"
mkdir -p "$fakes"
export CALLS="$HARNESS_TMP/calls" CF_RECORDS="$HARNESS_TMP/records" GOOD_TOKEN=good-token-0123456789abcdef
: > "$CALLS"; : > "$CF_RECORDS"
cat > "$fakes/curl" <<'FAKE'
#!/usr/bin/env bash
echo "curl $*" >> "$CALLS"
url="${*: -1}" method=GET data=""
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in -X) method="${args[$((i + 1))]}" ;; --data) data="${args[$((i + 1))]}" ;; esac
done
case "$url" in
  https://api.cloudflare.com/*) ;;
  https://ifconfig.me|https://api.ipify.org) [[ -n "${FAKE_IP-203.0.113.10}" ]] || exit 6; printf '%s' "${FAKE_IP-203.0.113.10}"; exit 0 ;;
  *) [[ -z "${FAKE_NO_CERT:-}" ]]; exit ;;
esac
token="$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p')"
answer() { printf '%s\n%s' "$2" "$1"; exit 0; }
[[ "${FAKE_CF:-}" != down ]] || exit 7
[[ "$token" == "$GOOD_TOKEN" && "${FAKE_CF:-}" != refused ]] || answer 403 '{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}'
path="${url#https://api.cloudflare.com/client/v4}"
case "$method $path" in
  "GET /zones?name=qualisoft.example") answer 200 '{"success":true,"result":[{"id":"zone1","name":"qualisoft.example"}]}' ;;
  "GET /zones?name="*) answer 200 '{"success":true,"result":[]}' ;;
  "GET /zones/zone1/dns_records?"*)
    name="$(sed -n 's/.*[?&]name=\([^&]*\).*/\1/p' <<< "$path")"
    found="$(grep -F "\"name\":\"${name//%2A/*}\"" "$CF_RECORDS" | paste -sd, -)"
    answer 200 "{\"success\":true,\"result\":[$found]}" ;;
  "POST /zones/zone1/dns_records")
    [[ "${FAKE_CF:-}" != readonly ]] || answer 403 '{"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}'
    printf '%s\n' "$data" >> "$CF_RECORDS"
    answer 200 '{"success":true,"result":{"id":"rec9"}}' ;;
  "DELETE /zones/zone1/dns_records/rec9")
    sed -i.bak '$d' "$CF_RECORDS"
    answer 200 '{"success":true,"result":{"id":"rec9"}}' ;;
esac
answer 404 '{"success":false,"errors":[{"code":7003,"message":"no route"}]}'
FAKE
chmod +x "$fakes/curl"
export PATH="$fakes:$PATH"

# record <type> <name> <content> [proxied]
record() {
  printf '{"type":"%s","name":"%s","content":"%s","proxied":%s}\n' "$1" "$2" "$3" "${4:-false}" >> "$CF_RECORDS"
}
