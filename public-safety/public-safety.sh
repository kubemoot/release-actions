#!/usr/bin/env bash
# Public-safety scan for a public repository: fails when a tracked file holds a name that
# belongs to one install or a secret, then runs gitleaks over the whole git history.
#
# Patterns (name: what it finds):
#   dijure-domain, harbor-host, robot-account   the names of one particular installation
#   github-token, github-fine-grained-token, gitlab-token, aws-access-key, private-key   secrets
#   private-address-192, private-address-10, private-address-172   private network addresses
#                                               (opt in: code that tests network policy names them)
# Findings print the file, the line and the pattern name, never the matched text.
#
# Allowlist: ROOT/.public-safety-allow holds "PATH|PATTERN|REASON" lines (PATTERN may be *).
# An entry covers exactly that file and that pattern, so one entry never hides another file or
# another kind of finding. A line without a reason is an error (exit 2).
#
# Scope: the files git tracks when ROOT is a git repository (gitleaks scans every commit);
# otherwise every file under ROOT except the .git, node_modules, public, resources, .tools and
# _docs directories at ROOT (gitleaks scans the directory).
#
# Usage: public-safety.sh [ROOT]
# Environment:
#   ROOT               the repository to scan when no argument is given (default: the current directory)
#   PATTERNS           space-separated pattern names (default: every name and secret pattern)
#   PRIVATE_ADDRESSES  true adds the three private-address patterns
#   GITLEAKS_BIN       the gitleaks binary (default: gitleaks on PATH)
# Exit status: 0 clean, 1 findings, 2 the scan could not run (bad allowlist, grep or gitleaks missing).
# Tested by tests/test-public-safety.sh.
set -euo pipefail

me="public-safety"
root="$(cd "${1:-${ROOT:-.}}" && pwd)"
skipped_dirs=(.git node_modules public resources .tools _docs)
allow="${root}/.public-safety-allow"
gitleaks="${GITLEAKS_BIN:-gitleaks}"

# name|case flag (i = ignore case)|extended regular expression. Written with classes so that
# this file does not match its own patterns.
declare -A REGEX=(
  [dijure-domain]='i|[A-Za-z0-9.-]*dijure[.]com'
  [harbor-host]='i|harbor-homela[b]'
  [robot-account]='-|robot[$][A-Za-z0-9_-]'
  [github-token]='-|gh[pousr]_[A-Za-z0-9]{20,}'
  [github-fine-grained-token]='-|github_pa[t]_[A-Za-z0-9_]{20,}'
  [gitlab-token]='-|glpa[t]-[A-Za-z0-9_-]{20,}'
  [aws-access-key]='-|AKI[A][0-9A-Z]{16}'
  [private-key]='-|-----BEGIN [A-Z ]*PRIVATE KEY'
  [private-address-192]='-|(^|[^0-9.])192[.]168[.][0-9]{1,3}[.][0-9]{1,3}([^0-9]|$)'
  [private-address-10]='-|(^|[^0-9.])10[.][0-9]{1,3}[.][0-9]{1,3}[.][0-9]{1,3}([^0-9]|$)'
  [private-address-172]='-|(^|[^0-9.])172[.](1[6-9]|2[0-9]|3[01])[.][0-9]{1,3}[.][0-9]{1,3}([^0-9]|$)'
)
default_patterns="dijure-domain harbor-host robot-account github-token github-fine-grained-token gitlab-token aws-access-key private-key"
addresses="private-address-192 private-address-10 private-address-172"
patterns="${PATTERNS:-${default_patterns}}"
[ "${PRIVATE_ADDRESSES:-false}" != true ] || patterns="${patterns} ${addresses}"

validate_allowlist() {
  local line path pattern reason n=0
  [ -f "$allow" ] || return 0
  while IFS= read -r line; do
    n=$((n + 1))
    [[ -z "$line" || "$line" == '#'* ]] && continue
    IFS='|' read -r path pattern reason <<<"$line"
    if [[ -z "$path" || -z "$pattern" || -z "${reason// /}" ]]; then
      echo "${me}: .public-safety-allow line ${n} needs PATH|PATTERN|REASON" >&2
      return 1
    fi
  done <"$allow"
}

# allowed PATH PATTERN: 0 when the allowlist covers that file and pattern.
allowed() {
  [ -f "$allow" ] || return 1
  grep -qE "^$(printf '%s' "$1" | sed 's/[][\.*^$/]/\\&/g')[|]($2|[*])[|]" "$allow"
}

# scan_pattern NAME: prints file:line:name for every unallowed match. Only grep's status 1
# (no match) is a pass; 2 or more is an error that stops the scan.
scan_pattern() {
  local name="$1" flag regex opts=(-HInE) hit file rc=0 out
  IFS='|' read -r flag regex <<<"${REGEX[$name]:-}"
  [ -n "${regex:-}" ] || { echo "${me}: unknown pattern ${name}" >&2; return 2; }
  [ "$flag" != i ] || opts+=(-i)
  ((${#files[@]} > 0)) || return 0
  out="$(cd "$root" && grep "${opts[@]}" -e "$regex" -- "${files[@]}")" || rc=$?
  if ((rc > 1)); then echo "${me}: grep failed (exit ${rc}) on pattern ${name}" >&2; return 2; fi
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    file="${hit%%:*}"
    allowed "$file" "$name" || echo "${file}:$(cut -d: -f2 <<<"$hit"):${name}"
  done <<<"$out"
}

run_gitleaks() {
  command -v "$gitleaks" >/dev/null 2>&1 || [ -x "$gitleaks" ] || { echo "${me}: gitleaks not found" >&2; return 2; }
  local mode=dir
  [ ! -e "$root/.git" ] || mode=git
  "$gitleaks" "$mode" --no-banner --redact --exit-code 1 "$root" >&2
}

# list_files: the NUL-separated paths to scan, relative to ROOT.
list_files() {
  if [ -e "$root/.git" ]; then
    git -C "$root" ls-files -z -- ':!.public-safety-allow'
    return
  fi
  local prune=() dir
  for dir in "${skipped_dirs[@]}"; do prune+=(-path "$root/$dir" -o); done
  find "$root" \( "${prune[@]}" -false \) -prune -o -type f ! -name .public-safety-allow -print0 | sed -z "s|^${root}/||"
}

validate_allowlist || exit 2
mapfile -d '' files < <(list_files)
found=0
for name in $patterns; do
  rc=0
  hits="$(scan_pattern "$name")" || rc=$?
  ((rc == 0)) || exit 2
  if [ -n "$hits" ]; then
    echo "${me}: ${hits//$'\n'/$'\n'${me}: }" >&2
    found=1
  fi
done
if ((found == 1)); then
  echo "${me}: internal names or secrets in public files (list above; add real false positives to .public-safety-allow with a reason)" >&2
fi
rc=0
run_gitleaks || rc=$?
((rc != 2)) || exit 2
((rc == 0)) || found=1
exit "$found"
