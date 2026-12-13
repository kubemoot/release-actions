#!/usr/bin/env bash
# Collects every https://kubemoot.org URL a repository ships: from its tracked files (Go strings,
# READMEs, chart NOTES.txt, package.json) and from extra paths. It prints nothing it cannot
# stand behind: an empty result fails (a collector that finds no URL in a repository that ships
# some is broken), and so does a missing extra path, a git or grep failure, or a grep without -P.
# It collects links, not names, and only what a reader can follow. Two kinds of occurrence are not collected:
#   - a URL in a code or fixture file that exercises URLs without shipping them: a file named *_test.*,
#     *.test.* or *.spec.*, or one under testdata/, fixtures/ or __tests__/. A Markdown, text or reStructuredText
#     file is never skipped for its path, and neither is a file under test/ or tests/.
#   - an identifier: a URL that names something and is never opened. Only these shapes count, and only the
#     matched string literal is dropped (another URL on the same line stays): the value of a name that ENDS in
#     uri, prefix or namespace (ProfileURI = "...", {URI: "..."}), a JSON Schema "$id" or "$schema", or the
#     input of a uuid or hash call (uuid.NewSHA1(ns, []byte("..."))). A URL under /docs/ is a page and always
#     counts, whatever it is assigned to, and so does prose that merely contains such a word.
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
# The identifier shapes (see above). Each prints only the URL of the literal (\K drops what precedes it); the
# URL pattern refuses /docs/, so a docs page is never an identifier.
quote="[\"'\`]"
id_url="${pattern/'kubemoot\.org'/'kubemoot\.org(?!/docs(?![\w.-]))'}(?=${quote})"
# shellcheck disable=SC2016 # regular expressions, nothing to expand
identifier='(?i)(?:\b\w*(?:uri|prefix|namespace)"?\s*(?::=|=|:)\s*(?:\[\]byte\()?QUOTE\K|"\$(?:id|schema)"\s*:\s*QUOTE\K|\b(?:uuid|sha1|sha256|md5)\.\w+\([^\n]*?\[\]byte\(QUOTE\K)URL'
identifier="${identifier//QUOTE/$quote}"
identifier="${identifier//URL/$id_url}"
# Code and fixture files that exercise URLs; Markdown and text files are scanned whatever their path.
test_paths=(':(exclude,glob)**/testdata/**' ':(exclude,glob)**/fixtures/**' ':(exclude,glob)**/__tests__/**'
  ':(exclude,glob)**/*_test.*' ':(exclude,glob)**/*.test.*' ':(exclude,glob)**/*.spec.*')
test_excludes=(--exclude-dir=testdata --exclude-dir=fixtures --exclude-dir=__tests__ --exclude='*_test.*' --exclude='*.test.*' --exclude='*.spec.*')
doc_paths=('*.md' '*.markdown' '*.txt' '*.rst')
doc_includes=(--include='*.md' --include='*.markdown' --include='*.txt' --include='*.rst')
found="$(mktemp)"
named="$(mktemp)"
trap 'rm -f "$found" "$named"' EXIT

# git grep and grep exit 0 on a match, 1 on none (normal), 2 or more on an error; -P must exist.
scan() {
  local rc=0
  "$@" || rc=$?
  ((rc <= 1)) || { echo "::error::$* failed with exit status ${rc}" >&2; exit 2; }
}

# scan_urls GREP_COMMAND...: the grep prints every URL (-o) with the URL pattern; the same command with the
# identifier pattern prints the identifier URLs, which are removed one for one in the end.
scan_urls() {
  local args=("$@") i
  scan "${args[@]}" >>"$found"
  for i in "${!args[@]}"; do [[ "${args[$i]}" == "$pattern" ]] && args[i]="$identifier"; done
  scan "${args[@]}" >>"$named"
}

git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "::error::${root} is not a git checkout" >&2; exit 2; }
# PCRE must work before anything depends on it: a probe that has to match.
probe_dir="$(mktemp -d)"
trap 'rm -rf "$probe_dir"; rm -f "$found" "$named"' EXIT
echo probe >"$probe_dir/f"
git -C "$probe_dir" grep --no-index -q -P 'pro(?!x)' -- f 2>/dev/null || { echo "::error::git grep -P (PCRE) is not available" >&2; exit 2; }
scan_urls git -C "$root" grep -I -h -o -P "$pattern" -- . "${test_paths[@]}"
scan_urls git -C "$root" grep -I -h -o -P "$pattern" -- "${doc_paths[@]}"
for path in ${EXTRA_PATHS:-}; do
  [[ -e "$path" ]] || { echo "::error::extra path ${path} does not exist" >&2; exit 2; }
  scan_urls grep -rIhoP "${test_excludes[@]}" "$pattern" "$path"
  scan_urls grep -rIhoP "${doc_includes[@]}" "$pattern" "$path"
done

# The identifier URLs come out one occurrence for one: a URL that is an identifier here and a link elsewhere stays.
urls="$(comm -23 <(sort "$found") <(sort "$named") | sed -E 's/[.,;:!?*]+$//' | sort -u)"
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
