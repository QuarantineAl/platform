# shellcheck shell=bash
# lib/cloudflare.sh — the DNS records `quarantine setup` adds.
# Needs lib/common.sh sourced first.
#
# The token is in the shell variable CF_TOKEN, never exported and never an
# argument: `ps` shows arguments to everyone.
#
# These return 0, or: 1 not found or refused by us, 2 Cloudflare doesn't
# answer, 3 the token is wrong or may not do this.

# _cf <method> <path> [json] — prints the reply.
_cf() {
  local reply status
  [[ "$CF_TOKEN" =~ ^[A-Za-z0-9_-]{20,200}$ ]] || return 3
  reply="$(printf 'header = "Authorization: Bearer %s"\n' "$CF_TOKEN" \
    | curl -sS --max-time 20 -K - -X "$1" -H 'Content-Type: application/json' ${3:+--data "$3"} \
        --write-out '\n%{http_code}' "https://api.cloudflare.com/client/v4$2" 2>/dev/null)" || return 2
  status="${reply##*$'\n'}"
  case "$status" in
    200) printf '%s' "${reply%$'\n'*}" ;;
    400|401|403) return 3 ;;
    *) return 2 ;;
  esac
}

# cf_zone <domain> — the id of the zone it belongs to: the longest that fits.
cf_zone() {
  local name="$1" reply id
  while [[ "$name" == *.* ]]; do
    reply="$(_cf GET "/zones?name=${name}")" || return
    id="$(yq -p json '.result[0].id // ""' <<< "$reply")" || return 2
    [[ -z "$id" ]] || { printf '%s\n' "$id"; return 0; }
    name="${name#*.}"
  done
  return 1
}

# _cf_now <zone> <name> — the addresses that name has: "A 203.0.113.10, …".
_cf_now() {
  local reply
  reply="$(_cf GET "/zones/$1/dns_records?per_page=100&name=${2//\*/%2A}")" || return
  yq -p json '.result[] | select(.type == "A" or .type == "AAAA" or .type == "CNAME")
    | .type + " " + .content + "|" + (.proxied | tostring)' <<< "$reply" \
    | sed -e "s/|true$/ (behind Cloudflare's proxy)/" -e 's/|[^|]*$//' | paste -sd, - | sed 's/,/, /g'
}

# cf_plan <zone> <domain> <ip> — one line for each name, with tabs between:
#   new|same|other <name> <what it points to now>
# auth. and panel. are listed only when they have a record of their own that
# points elsewhere, since it wins over the wildcard.
cf_plan() {
  local name now
  for name in "$2" "*.$2" "auth.$2" "panel.$2"; do
    now="$(_cf_now "$1" "$name")" || return
    case "$now" in
      "") [[ "$name" == auth.* || "$name" == panel.* ]] || printf 'new\t%s\t\n' "$name" ;;
      "A $3") [[ "$name" == auth.* || "$name" == panel.* ]] || printf 'same\t%s\t\n' "$name" ;;
      *) printf 'other\t%s\t%s\n' "$name" "$now" ;;
    esac
  done
}

# cf_apply <zone> <domain> <ip> — adds the `new` names of the plan on stdin.
# Adds nothing when one of them is `other`. With nothing to add it still
# tries a record and removes it: the certificates need the same right. It is
# another one each time, or one that stayed behind would be refused.
cf_apply() {
  local plan kind name added=0 reply id rc=0
  plan="$(cat)"
  ! grep -q '^other' <<< "$plan" || return 1
  while IFS=$'\t' read -r kind name _; do
    [[ "$kind" == new ]] || continue
    _cf POST "/zones/$1/dns_records" "{\"type\":\"A\",\"name\":\"${name}\",\"content\":\"$3\",\"proxied\":false,\"ttl\":300,\"comment\":\"quarantine setup\"}" >/dev/null || rc=$?
    (( rc == 0 )) || break
    added=1
  done <<< "$plan"
  if (( rc == 0 && ! added )); then
    reply="$(_cf POST "/zones/$1/dns_records" "{\"type\":\"TXT\",\"name\":\"_quarantine-setup.$2\",\"content\":\"\\\"test-${RANDOM}${RANDOM}\\\"\",\"ttl\":60}")" || rc=$?
    if (( rc == 0 )); then
      id="$(yq -p json '.result.id' <<< "$reply")"
      _cf DELETE "/zones/$1/dns_records/${id}" >/dev/null || warn "could not remove the test record _quarantine-setup.$2; you can delete it"
    fi
  fi
  (( rc != 3 )) || warn "this token may not change the records; it needs Zone → DNS → Edit"
  return "$rc"
}
