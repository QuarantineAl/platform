# shellcheck shell=bash
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"

# Checks the docs: README.md and every .md under docs/, except
# docs/superpowers/ (working notes, not part of the core). It also runs in a core-only tree,
# where docs/org/ and the organization's files do not exist.
#
#   1. every relative link points at a file or folder that exists
#   2. no link under docs/site/ starts with /platform/ (use relative paths)
#   3. every page under docs/site/ and docs/org/ has frontmatter with a
#      title, and no "# Title" line outside code blocks (the site draws the
#      title)
#   4. outside docs/org/, no page uses the project's own website domain;
#      example commands and URLs use *.example domains instead
#   5. no page outside docs/org/ links into docs/org/ (docs/org/ is the
#      organization's own and is not in the core, so the link would break)
#   6. a relative link under docs/site/ stays inside docs/site/ and points
#      at a page or an image (the docs site imports only that folder; link
#      to anything else with a full GitHub URL)
#   7. the organization guides exist, have title, description and
#      sidebar.order, and every line of a ```bash block that starts with
#      `quarantine ` or `sudo quarantine ` names a core command. A reader
#      copies these commands into a fresh install, which has no other. A
#      block showing an organization's own command is marked with an
#      <!-- example-extension --> line right before it.

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 1

# The organization's own pages, if this tree has them.
org_dir=""
[[ -d docs/org ]] && org_dir="$(cd docs/org && pwd -P)"
site_dir="$(cd docs/site && pwd -P)"

# The project's own website domain. Docs must not use it as an example
# domain: examples use *.example. Built from pieces so this file does not
# contain it and trip its own check.
domain="quarantine"".al"

# known: files that still name the project's domain and have not been
# cleaned up yet.
# Empty now: every public page is clean. A file listed here that no longer
# has the domain is an error, so the list cannot go stale.
known_domain_files=()

# strip_code <file>: the file with fenced code blocks blanked out, so line
# numbers stay the same and links or headings inside code are ignored.
strip_code() {
  awk '/^[[:space:]]*(```|~~~)/ { fence = !fence; print ""; next } fence { print ""; next } { print }' "$1"
}

files=()
while IFS= read -r f; do files+=("$f"); done < <(
  { [[ -f README.md ]] && echo README.md; find docs -name '*.md' -not -path 'docs/superpowers/*'; } | sort
)

for f in "${files[@]}"; do
  dir="$(dirname "$f")"
  text="$(strip_code "$f")"

  # 1 and 2: links.
  while IFS= read -r link; do
    [[ -n "$link" ]] || continue
    target="${link#\](}"
    target="${target%)}"
    case "$target" in
      /platform/*)
        [[ "$f" == docs/site/* ]] && fail "$f: link starts with /platform/ (use a relative path): $target"
        continue ;;
      http://* | https://* | mailto:* | /* | '#'*) continue ;;
    esac
    path="${target%%#*}"
    path="${path%%\?*}"
    [[ -n "$path" ]] || continue
    if [[ ! -e "$dir/$path" ]]; then
      fail "$f: broken link: $target"
      continue
    fi

    # 6: a page under docs/site/ may link only to a page (.md) or an image
    # inside docs/site/. The docs site imports only that folder, so any other
    # relative link breaks its build.
    if [[ "$f" == docs/site/* ]]; then
      if [[ -d "$dir/$path" ]]; then
        abs="$(cd "$dir/$path" && pwd -P)/"
      else
        abs="$(cd "$(dirname "$dir/$path")" && pwd -P)/$(basename "$path")"
      fi
      site_ok=0
      case "$abs" in
        "$site_dir"/*)
          case "$abs" in
            *.md | *.png | *.jpg | *.jpeg | *.gif | *.svg | *.webp) site_ok=1 ;;
          esac ;;
      esac
      ((site_ok)) || fail "$f: relative link to something outside docs/site/ or not a page: $target (use a full https://github.com/QuarantineAl/platform/blob/main/... URL)"
    fi

    # 5: links into docs/org/.
    if [[ -n "$org_dir" && "$f" != docs/org/* ]]; then
      if [[ -d "$dir/$path" ]]; then
        abs="$(cd "$dir/$path" && pwd -P)"
      else
        abs="$(cd "$(dirname "$dir/$path")" && pwd -P)/$(basename "$path")"
      fi
      case "$abs/" in
        "$org_dir"/*) fail "$f: links into docs/org/, which is not in the core: $target" ;;
      esac
    fi
  done < <(grep -oE '\]\([^)[:space:]]+\)' <<< "$text" || true)

  # 3: frontmatter and title, for the pages the docs site imports.
  if [[ "$f" == docs/site/* || "$f" == docs/org/* ]]; then
    first="$(head -n 1 "$f")"
    if [[ "$first" != "---" ]]; then
      fail "$f: must start with frontmatter (a --- line)"
    else
      front="$(awk 'NR == 1 { next } /^---[[:space:]]*$/ { exit } { print }' "$f")"
      grep -qE '^title:[[:space:]]*[^[:space:]]' <<< "$front" || fail "$f: frontmatter has no title:"
    fi
    if grep -qE '^# ' <<< "$text"; then
      fail "$f: has a '# ' title line; the site draws the title from the frontmatter"
    fi
  fi

  # 4: the project's own domain used as an example.
  if [[ "$f" != docs/org/* ]] && grep -qF "$domain" "$f"; then
    listed=0
    for k in "${known_domain_files[@]}"; do [[ "$k" == "$f" ]] && listed=1; done
    ((listed)) || fail "$f: names the project's own domain; use an *.example domain in examples"
  fi
done

for k in "${known_domain_files[@]}"; do
  if [[ ! -f "$k" ]] || ! grep -qF "$domain" "$k"; then
    fail "$k: is in the known list but no longer names the project's domain; remove it from the list"
  fi
done

# 7: the organization guides.
core_cmds="$(sed -n 's/^_QUARANTINE_CORE_COMMANDS=(\(.*\))$/\1/p' bin/quarantine)"
[[ -n "$core_cmds" ]] || fail "no _QUARANTINE_CORE_COMMANDS list found in bin/quarantine"

# bash_command_lines <file>: "<line number><TAB><line>" for each line inside
# a ```bash block that is not marked as an example extension. The marker
# counts only for the block that follows it, with nothing but blank lines
# in between.
bash_command_lines() {
  awk '
    !fence && /^[[:space:]]*<!--[[:space:]]*example-extension[[:space:]]*-->[[:space:]]*$/ { mark = 1; next }
    /^[[:space:]]*(```|~~~)/ {
      if (!fence) { fence = 1; bash = ($0 ~ /^[[:space:]]*(```|~~~)bash([[:space:]]|$)/ && !mark); mark = 0 }
      else { fence = 0; bash = 0 }
      next
    }
    !fence && /[^[:space:]]/ { mark = 0 }
    fence && bash { print NR "\t" $0 }
  ' "$1"
}

for g in start upgrade what-goes-where overrides pinned; do
  f="docs/site/guides/organizations/${g}.md"
  if [[ ! -f "$f" ]]; then
    fail "$f: missing"
    continue
  fi
  front="$(awk 'NR == 1 { next } /^---[[:space:]]*$/ { exit } { print }' "$f")"
  grep -qE '^description:[[:space:]]*[^[:space:]]' <<< "$front" || fail "$f: frontmatter has no description:"
  grep -qE '^sidebar:' <<< "$front" && grep -qE '^[[:space:]]+order:[[:space:]]*[0-9]+' <<< "$front" \
    || fail "$f: frontmatter has no sidebar.order"

  while IFS=$'\t' read -r n line; do
    [[ -n "$n" ]] || continue
    line="${line#"${line%%[![:space:]]*}"}"
    [[ "$line" =~ ^(sudo[[:space:]]+)?quarantine[[:space:]]+([^[:space:]]+) ]] || continue
    cmd="${BASH_REMATCH[2]}"
    [[ " $core_cmds " == *" $cmd "* ]] \
      || fail "$f:$n: 'quarantine $cmd' is not a core command (mark an example with <!-- example-extension -->)"
  done < <(bash_command_lines "$f")
done
