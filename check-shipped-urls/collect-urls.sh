#!/usr/bin/env bash
# Collects every https://kubemoot.org URL a repository ships: from its tracked files (Go strings,
# READMEs, chart NOTES.txt, package.json) and from extra paths. It prints nothing it cannot
# stand behind: an empty result fails (a collector that finds no URL in a repository that ships
# some is broken), and so does a missing extra path, a git or grep failure, or a grep without -P.
# Checking the URLs is the caller's job (the docs Publish Release dry run checks them offline
# against the site it is about to publish). Fragments stay on the URL.
#
# Environment:
#   ROOT         the repository checkout (default: the current directory)
#   EXTRA_PATHS  whitespace-separated files or directories scanned in addition to tracked files
#   MIN_URLS     the fewest distinct URLs that count as a result (default 1)
#   OUTPUT       the file the URLs are written to, one per line (default: standard output)
# Exit status: 0 collected, 1 fewer than MIN_URLS found, 2 an input or a tool is unusable, 64 usage.
set -euo pipefail

root="${ROOT:-.}"
min="${MIN_URLS:-1}"
[[ -d "$root" ]] || { echo "::error::ROOT ${root} is not a directory" >&2; exit 64; }
[[ "$min" =~ ^[0-9]+$ ]] || { echo "::error::MIN_URLS ${min} is not a number" >&2; exit 64; }
# The host must end at kubemoot.org (not kubemoot.org.example); the rest is the URL's path.
pattern='https://kubemoot\.org(?![A-Za-z0-9-]|\.[A-Za-z0-9])[A-Za-z0-9._~:/?#@!&*+,;=%-]*+'
found="$(mktemp)"
trap 'rm -f "$found"' EXIT

# git grep and grep exit 0 on a match, 1 on none (normal), 2 or more on an error; -P must exist.
scan() {
  local rc=0
  "$@" >>"$found" || rc=$?
  ((rc <= 1)) || { echo "::error::$* failed with exit status ${rc}" >&2; exit 2; }
}

git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "::error::${root} is not a git checkout" >&2; exit 2; }
# PCRE must work before anything depends on it: a probe that has to match.
probe_dir="$(mktemp -d)"
trap 'rm -rf "$probe_dir"; rm -f "$found"' EXIT
echo probe >"$probe_dir/f"
git -C "$probe_dir" grep --no-index -q -P 'pro(?!x)' -- f 2>/dev/null || { echo "::error::git grep -P (PCRE) is not available" >&2; exit 2; }
scan git -C "$root" grep -I -h -o -P "$pattern" -- .
for path in ${EXTRA_PATHS:-}; do
  [[ -e "$path" ]] || { echo "::error::extra path ${path} does not exist" >&2; exit 2; }
  scan grep -rIhoP "$pattern" "$path"
done

urls="$(sed -E 's/[.,;:!?*]+$//' "$found" | sort -u)"
count=0
[[ -z "$urls" ]] || count="$(wc -l <<<"$urls")"
if ((count < min)); then
  echo "::error::found ${count} kubemoot.org URL(s) in ${root}, expected at least ${min}" >&2
  exit 1
fi
if [[ -n "${OUTPUT:-}" ]]; then
  printf '%s\n' "$urls" >"$OUTPUT"
elif ((count > 0)); then
  printf '%s\n' "$urls"
fi
echo "collect-urls: ${count} URL(s) from ${root}" >&2
