#!/usr/bin/env bash
# Fails when a workflow or action pins kubemoot/release-actions by a sha whose comment names a branch
# (agent/arm64, ...) instead of main or a release: a branch pin is a stand-in the steward swaps for the
# merged sha, and a rebase-merge changes that sha, so a branch pin must never reach main.
#
# Usage: check-branch-pins.sh [FILE ...]   (default: .github/workflows/*.y*ml and .github/actions/*/action.y*ml)
# Env: CI set -> findings fail; unset (a developer's pre-push) -> findings are printed as warnings and the exit is 0,
#      so a branch can carry its stand-in pins until the steward swaps them. CHECK_BRANCH_PINS=strict fails always.
# Exit: 0 clean (or warnings outside CI), 1 findings.
# Tested by tests/test-check-branch-pins.sh.
set -euo pipefail

files=("$@")
if [ "${#files[@]}" -eq 0 ]; then
  shopt -s nullglob
  files=(.github/workflows/*.y*ml .github/actions/*/action.y*ml)
fi

found=0
for f in "${files[@]}"; do
  [ -f "$f" ] || continue
  # a `uses:` of release-actions whose trailing comment names an agent/ branch or any ref other than main or a version
  while IFS= read -r line; do
    echo "${f}: ${line}"
    found=1
  done < <(grep -nE 'uses:[[:space:]]*kubemoot/release-actions/[^@[:space:]]+@[0-9a-f]{40}[[:space:]]*#.*(agent/|branch)' "$f" || true)
done

if [ "$found" -eq 0 ]; then
  echo "release-actions pins: none names a branch"
  exit 0
fi
echo "release-actions pins above name a branch: swap each for the merged commit sha of release-actions main" >&2
if [ -n "${CI:-}" ] || [ "${CHECK_BRANCH_PINS:-}" = strict ]; then exit 1; fi
echo "(warning only outside CI: the steward swaps them before merge)" >&2
exit 0
