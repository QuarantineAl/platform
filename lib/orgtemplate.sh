# shellcheck shell=bash
# lib/orgtemplate.sh — a new organization's first files, from templates/org.
# Needs lib/common.sh sourced first.

# org_template_write <dir> <version> <commit> — writes them to <dir>, which
# must be new or empty, pinned to that platform release.
org_template_write() {
  local dir="$1" version="$2" commit="$3" f
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'${version}' is not a version like 1.8.0"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "'${commit}' is not a commit (40 hex characters)"
  [[ ! -e "$dir" || -z "$(ls -A "$dir")" ]] || die "${dir} is not empty"
  mkdir -p "$dir" || die "could not create ${dir}"
  cp -R "${QUARANTINE_CORE}/templates/org/." "$dir/" || die "could not write to ${dir}"
  # The same two files as the platform's own; a second copy would go stale.
  cp "${QUARANTINE_CORE}/.sops.yaml" "${QUARANTINE_CORE}/.gitignore" "$dir/" || die "could not write to ${dir}"
  while IFS= read -r f; do
    sed -i.bak -e "s/__VERSION__/${version}/g" -e "s/__COMMIT__/${commit}/g" "$f" && rm -f "$f.bak" \
      || die "could not write ${f}"
  done < <(grep -rlE '__(VERSION|COMMIT)__' "$dir")
}
