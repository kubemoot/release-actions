#!/usr/bin/env bash
# Checks every https://kubemoot.org URL a repository ships. The URLs come from the repository's
# tracked files (Go strings, READMEs, chart NOTES.txt, package.json) and from extra paths such
# as the generated release notes. Each URL is checked against the live site; one that fails
# there is checked against the docs preview, because a page can exist only in the docs release
# published in the same sitting, and then passes with a note. A URL on neither fails the run.
# Fragments are not checked (a page's headings are checked by the docs repository).
#
# Environment:
#   ROOT          the repository checkout (default: the current directory)
#   EXTRA_PATHS   whitespace-separated files or directories scanned in addition to tracked files
#   LIVE_BASE     the live site (default https://kubemoot.org)
#   PREVIEW_BASE  the docs preview (a LAN address the caller passes from a repository variable;
#                 empty means no preview, so a URL missing from the live site fails)
# Exit status: 0 every URL resolves, 1 at least one does not, 64 usage.
set -euo pipefail

site=https://kubemoot.org
live="${LIVE_BASE:-$site}"
preview="${PREVIEW_BASE:-}"
root="${ROOT:-.}"
[[ -d "$root" ]] || { echo "::error::ROOT ${root} is not a directory" >&2; exit 64; }
# The host must end at kubemoot.org (not kubemoot.org.example); the rest is the URL's path.
pattern='https://kubemoot\.org(?![A-Za-z0-9-]|\.[A-Za-z0-9])[A-Za-z0-9._~:/?#@!&*+,;=%-]*+'

# collect_urls: every distinct URL, trailing sentence punctuation removed.
collect_urls() {
  local path
  {
    git -C "$root" ls-files -z | (cd "$root" && xargs -0 -r grep -IhoP "$pattern" 2>/dev/null) || true
    for path in ${EXTRA_PATHS:-}; do
      grep -rIhoP "$pattern" "$path" 2>/dev/null || true
    done
  } | sed -E 's/[.,;:!?*]+$//' | sort -u
}

# reachable BASE URL: true when the URL's path answers 2xx on BASE (redirects followed).
reachable() {
  [[ -n "$1" ]] || return 1
  local path="${2#"$site"}"
  curl -fsSL -o /dev/null --max-time 20 --retry 2 --retry-delay 2 "${1}${path%%#*}" 2>/dev/null
}

checked=0
failed=0
while IFS= read -r url; do
  [[ -n "$url" ]] || continue
  checked=$((checked + 1))
  if reachable "$live" "$url"; then
    continue
  elif reachable "$preview" "$url"; then
    echo "::notice::${url} is not on the live site yet; the docs preview serves it (published with the docs release of this sitting)"
  else
    echo "::error::${url} answers on neither the live site nor the docs preview"
    failed=$((failed + 1))
  fi
done < <(collect_urls)

echo "check-shipped-urls: ${checked} URL(s) checked, ${failed} failed"
((failed == 0))
