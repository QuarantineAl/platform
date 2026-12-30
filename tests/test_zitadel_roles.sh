# shellcheck shell=bash
# ZITADEL_INTERNALAUTHZ_ROLEPERMISSIONMAPPINGS replaces Zitadel's whole role
# list. So it must be the list of the Zitadel version we pin, plus our own
# ORG_USER_DELETER, and nothing else. Otherwise an upgrade that adds a
# permission to a role would leave it out here, and nobody would notice.
#
# Zitadel's list is downloaded, so without internet that part is skipped.
# In CI a failed download is a failure.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
compose="$root/infra/identity/zitadel/compose.yaml"

# Both lists are printed the same way: one "ROLE permission" per line.
lines='.[] | .role as $r | .permissions[] | $r + " " + .'

ours="$(yq '.services.zitadel-api.environment.ZITADEL_INTERNALAUTHZ_ROLEPERMISSIONMAPPINGS // "[]"' "$compose" \
  | yq -p json -o tsv "$lines")" || fail "our role list is not valid JSON"
assert_eq "ORG_USER_DELETER user.delete" "$(grep '^ORG_USER_DELETER ' <<< "$ours")" \
  "ORG_USER_DELETER can delete people and nothing else"

image="$(yq '.services.zitadel-api.image' "$compose")"
version="${image##*:}"
url="https://raw.githubusercontent.com/zitadel/zitadel/$version/cmd/defaults.yaml"
if curl -fsSL --retry 3 --max-time 60 -o "$HARNESS_TMP/defaults.yaml" "$url"; then
  theirs="$(yq -o json '.InternalAuthZ.RolePermissionMappings | map({"role": .Role, "permissions": .Permissions})' \
    "$HARNESS_TMP/defaults.yaml" | yq -p json -o tsv "$lines")"
  assert_contains "$theirs" "IAM_OWNER iam.write" "Zitadel's own list was read from $url"
  if ! changes="$(diff <(sort <<< "$theirs") <(grep -v '^ORG_USER_DELETER ' <<< "$ours" | sort))"; then
    fail "our role list is not the one of Zitadel $version ('<': only in Zitadel's, '>': only in ours).
Copy the changes into $compose:
$changes"
  fi
elif [[ -n "${CI:-}" ]]; then
  fail "could not download $url"
else
  echo "  skip: could not download $url, role list not compared with Zitadel's"
fi
