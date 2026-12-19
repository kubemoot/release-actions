#!/usr/bin/env bash
# Fails a pull request that removes a test or an inventoried surface item without a recorded
# decision. Configured by environment:
#   BASE               the base commit of the pull request; empty means not a pull request (note, exit 0)
#   ROOT               the repository root (default: the current directory)
#   INVENTORY          optional: path, relative to ROOT, of a committed surface inventory
#   INVENTORY_COMMAND  optional: a command that prints the inventory; its output must equal INVENTORY
# A recorded decision is a commit between BASE and HEAD whose subject is `type!:` or `type(scope)!:`,
# or whose message has a line starting `BREAKING CHANGE` or `Removes:`. A removed test is also allowed
# by a commit message that names it (whole word); a removed surface item is not.
# Exit 0 clean, 1 findings (one per line), 2 could not run.
set -euo pipefail

BASE="${BASE:-}"
ROOT="${ROOT:-${PWD}}"
INVENTORY="${INVENTORY:-}"
INVENTORY_COMMAND="${INVENTORY_COMMAND:-}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
findings=0
range=""
messages=""

finding() {
  printf 'FAIL %s\n' "$*"
  findings=$((findings + 1))
}

die() {
  echo "error: $*" >&2
  exit 2
}

# has_marker: a commit in the range says feat!, BREAKING CHANGE or a Removes: line. The messages are
# read once into a variable: a pipe into `grep -q` would fail under pipefail when grep stops early.
has_marker() {
  local subjects
  subjects="$(git log --format='%s' "${BASE}..HEAD")" || die "cannot read the commits since ${BASE}"
  # The subject-only check is deliberately redundant: it keeps parity with kubemoot's arch_has_marker.
  grep -qE '^[a-z]+(\([^)]*\))?!:|^BREAKING CHANGE|^Removes:' <<<"${messages}" ||
    grep -qE '^[a-z]+(\([^)]*\))?!:' <<<"${subjects}"
}

# sorted_names SIGN NAMES: the names of one sign, one per line, sorted.
sorted_names() {
  awk -F'\t' -v sign="$1" '$1 == sign { print $2 }' <<<"$2" | LC_ALL=C sort -u
}

# removed_test_names: names removed by the diff and added back nowhere in it (a move keeps the name).
removed_test_names() {
  local diff names
  diff="$(git -c core.quotePath=false diff --no-ext-diff --src-prefix=a/ --dst-prefix=b/ -M -U0 --no-color "${range}")" || die "cannot diff ${range} (is the checkout deep enough? use fetch-depth: 0)"
  names="$(awk -f "${here}/removed-tests.awk" <<<"${diff}")"
  comm -23 <(sorted_names '-' "${names}") <(sorted_names '+' "${names}")
}

check_tests() {
  local removed name
  removed="$(removed_test_names)"
  [ -n "${removed}" ] || return 0
  has_marker && return 0
  while IFS= read -r name; do
    [ -n "${name}" ] || continue
    grep -qwF -- "${name}" <<<"${messages}" ||
      finding "removes the test '${name}' and no commit says feat!, BREAKING CHANGE, a 'Removes:' line, or names it"
  done <<<"${removed}"
}

# only_in PREFIX DIFF COUNT: up to COUNT diff lines that start with PREFIX, joined with '|'.
only_in() {
  { grep -- "^$1" <<<"$2" || true; } | head -n "$3" | sed 's/^[<>] //' | tr '\t\n' ' |'
}

check_drift() {
  local now diff_out
  if [ ! -s "${INVENTORY}" ]; then
    if [ -n "${INVENTORY_COMMAND}" ]; then
      finding "the inventory ${INVENTORY} is missing or empty; create it with: ${INVENTORY_COMMAND} > ${INVENTORY}"
    else
      finding "the inventory ${INVENTORY} is missing or empty"
    fi
    return 0
  fi
  [ -n "${INVENTORY_COMMAND}" ] || return 0
  now="$(bash -c "${INVENTORY_COMMAND}")" || die "the inventory command failed: ${INVENTORY_COMMAND}"
  diff_out="$(diff <(printf '%s\n' "${now}") "${INVENTORY}" || true)"
  [ -z "${diff_out}" ] && return 0
  finding "the surface differs from ${INVENTORY}; regenerate it with '${INVENTORY_COMMAND} > ${INVENTORY}' (a removal then needs a recorded decision). In the code only: $(only_in '<' "${diff_out}" 5) In the file only: $(only_in '>' "${diff_out}" 10)"
}

check_removed_items() {
  local removed line
  # A first introduction has no inventory at BASE: nothing can have been removed.
  git cat-file -e "${BASE}:./${INVENTORY}" 2>/dev/null || return 0
  removed="$(comm -23 <(git show "${BASE}:./${INVENTORY}" | LC_ALL=C sort -u) <(LC_ALL=C sort -u "${INVENTORY}" 2>/dev/null || true))"
  [ -n "${removed}" ] || return 0
  has_marker && return 0
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    finding "removes the surface item '$(tr '\t' ' ' <<<"${line}")' with no recorded decision: a commit must say feat!, BREAKING CHANGE or a 'Removes:' line"
  done <<<"${removed}"
}

check_surface() {
  [ -n "${INVENTORY}" ] || return 0
  case "${INVENTORY}" in /*) die "INVENTORY must be a path relative to ROOT" ;; *) ;; esac
  check_drift
  check_removed_items
}

main() {
  if [ -z "${BASE}" ]; then
    echo "note: no BASE, so this is not a pull request and there is no diff to read; the guard runs on pull requests"
    exit 0
  fi
  cd "${ROOT}" || die "cannot enter ROOT ${ROOT}"
  git rev-parse --verify --quiet "${BASE}^{commit}" >/dev/null || die "BASE ${BASE} is not a commit here (is the checkout deep enough? use fetch-depth: 0)"
  range="${BASE}...HEAD"
  messages="$(git log --format='%B' "${BASE}..HEAD")" || die "cannot read the commits since ${BASE}"
  check_tests
  check_surface
  if [ "${findings}" -gt 0 ]; then exit 1; fi
  echo "ok: no test or surface item was removed without a recorded decision"
}

main
