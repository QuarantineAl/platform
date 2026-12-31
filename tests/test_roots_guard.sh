#!/usr/bin/env bash
# Static check: core files are read from the core root, org files from the
# org root. Core root: QUARANTINE_HOME / QUARANTINE_CORE / CORE_ROOT. Org
# root: QUARANTINE_REPO / org_root. The old name repo_root meant both, so it
# must not come back.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 1

# A tripwire for the common patterns, not a full proof: a path built some
# other way will not be caught.
files=(bin/quarantine lib/*.sh provisioners/*.sh)
while IFS= read -r f; do files+=("$f"); done < <(find infra scripts -type f -name '*.sh' 2>/dev/null | sort)

# check <msg> <grep args...>: fail, listing file:line, when grep finds anything.
check() {
  local msg="$1" hits
  shift
  hits="$(grep -nH "$@" "${files[@]}")"
  if [[ -n "$hits" ]]; then
    fail "$msg:"
    printf '    %s\n' "${hits//$'\n'/$'\n'    }" >&2
  fi
}

check "the word repo_root or REPO_ROOT_SELF is back" -wE 'repo_root|REPO_ROOT_SELF'
core_from_org='(QUARANTINE_REPO|org_root)}?/(provisioners|lib|catalog\.yaml|VERSION|environments/_template)'
check "a core file is read from the org root" -E "$core_from_org"
# lib/orgtemplate.sh makes a new organization's first files from the core's own.
for i in "${!files[@]}"; do [[ "${files[$i]}" != lib/orgtemplate.sh ]] || unset "files[$i]"; done
check "an org file is read from the core root" \
  -E '(QUARANTINE_HOME|QUARANTINE_CORE|CORE_ROOT)}?/(environments/[^_]|extensions/|\.sops\.yaml|catalog\.org\.yaml|\.quarantine-locks)'

# The guard itself: a fixture line like the one that was once in infra/ must
# be caught (the scan above only proves the real files are clean).
fixture="$HARNESS_TMP/fixture.sh"
printf 'source "${QUARANTINE_REPO}/lib/common.sh"\n' > "$fixture"
grep -qE "$core_from_org" "$fixture" || fail "the guard misses a core path read from QUARANTINE_REPO"
