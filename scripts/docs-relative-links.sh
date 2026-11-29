#!/usr/bin/env bash
# One-off converter: turns the site links in a docs folder into relative
# links, so the pages read correctly on GitHub.
#
#   scripts/docs-relative-links.sh docs/site
#
# Rewrites ](/platform/<path>/) and ](/platform/<path>/#anchor) to the
# relative path of <docs_dir>/<path>.md (or <path>/index.md) from the page
# the link is in. The anchor is kept. If any target file is missing it
# prints each broken link, changes nothing, and exits 1.
set -euo pipefail

[[ $# -eq 1 && -d "$1" ]] || { echo "usage: $0 <docs_dir>" >&2; exit 2; }
docs_dir="${1%/}"

# relative_path <from_dir> <to_file>: both relative to docs_dir, no leading ./
relative_path() {
  local -a from to
  local i=0 out=""
  IFS=/ read -ra from <<< "$1"
  IFS=/ read -ra to <<< "$2"
  [[ -z "$1" ]] && from=()
  while ((i < ${#from[@]} && i < ${#to[@]} - 1)) && [[ "${from[i]}" == "${to[i]}" ]]; do
    i=$((i + 1))
  done
  local j
  for ((j = i; j < ${#from[@]}; j++)); do out+="../"; done
  for ((j = i; j < ${#to[@]}; j++)); do out+="${to[j]}/"; done
  printf '%s\n' "${out%/}"
}

# target_file <path>: the page a site path points at, relative to docs_dir.
target_file() {
  local p="${1#/}"
  p="${p%/}"
  if [[ -z "$p" ]]; then echo "index.md"
  elif [[ -f "$docs_dir/$p.md" ]]; then echo "$p.md"
  elif [[ -f "$docs_dir/$p/index.md" ]]; then echo "$p/index.md"
  fi
}

# Pass 1: check every link and build the replacements. Nothing is written yet.
missing=0
count=0
declare -A new_content=()
while IFS= read -r -d '' page; do
  rel="${page#"$docs_dir"/}"
  dir="$(dirname "$rel")"
  [[ "$dir" == "." ]] && dir=""
  content="$(cat "$page"; printf x)"
  content="${content%x}"
  changed=0
  # Every distinct link in this page.
  while IFS= read -r link; do
    [[ -n "$link" ]] || continue
    old="](${link})"
    target="${link#/platform}"
    anchor=""
    if [[ "$target" == *"#"* ]]; then
      anchor="#${target#*#}"
      target="${target%%#*}"
    fi
    file="$(target_file "$target")"
    if [[ -z "$file" ]]; then
      echo "missing target: $rel links to $link" >&2
      missing=1
      continue
    fi
    new="]($(relative_path "$dir" "$file")${anchor})"
    # Count every occurrence, then replace them all.
    rest="$content"
    while [[ "$rest" == *"$old"* ]]; do
      count=$((count + 1))
      rest="${rest#*"$old"}"
    done
    content="${content//"$old"/"$new"}"
    changed=1
  done < <(grep -oE '\]\(/platform/[^)[:space:]]*\)' "$page" | sed -e 's/^](//' -e 's/)$//' | sort -u)
  if ((changed)); then new_content["$page"]="$content"; fi
done < <(find "$docs_dir" -name '*.md' -print0 | sort -z)

if ((missing)); then
  echo "nothing changed: fix the missing targets first" >&2
  exit 1
fi

# Pass 2: write.
for page in "${!new_content[@]}"; do
  printf '%s' "${new_content[$page]}" > "$page"
done
echo "rewrote $count link(s) in ${#new_content[@]} page(s)"
