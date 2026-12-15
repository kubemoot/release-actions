#!/usr/bin/env bash
# Tests for check-branch-pins.sh. Usage: bash tests/test-check-branch-pins.sh
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/check-branch-pins.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi; }
sha=0123456789abcdef0123456789abcdef01234567
printf 'jobs:\n  a:\n    steps:\n      - uses: kubemoot/release-actions/setup@%s # release-actions main (kubemoot/release-actions#32)\n      - uses: actions/checkout@%s # v7.0.1\n' "$sha" "$sha" > "${work}/main.yaml"
printf 'jobs:\n  a:\n    steps:\n      - uses: kubemoot/release-actions/setup@%s # release-actions agent/arm64\n' "$sha" > "${work}/branch.yaml"
printf 'jobs:\n  a:\n    uses: kubemoot/release-actions/.github/workflows/x.yaml@%s # release-actions branch foo\n' "$sha" > "${work}/branch2.yaml"
rc() { local r=0; bash "$@" >/dev/null 2>&1 || r=$?; echo "$r"; }
check "main pins pass in CI" 0 "$(CI=1 rc "$script" "${work}/main.yaml")"
check "an agent/ pin fails in CI" 1 "$(CI=1 rc "$script" "${work}/branch.yaml")"
check "a reusable-workflow branch pin fails in CI" 1 "$(CI=1 rc "$script" "${work}/branch2.yaml")"
check "an agent/ pin only warns outside CI" 0 "$(unset CI; rc "$script" "${work}/branch.yaml")"
check "the warning is printed" 1 "$(env -u CI bash "$script" "${work}/branch.yaml" 2>&1 | grep -c 'warning only')"
check "strict fails outside CI" 1 "$(unset CI; CHECK_BRANCH_PINS=strict rc "$script" "${work}/branch.yaml")"
check "the finding names the file and line" 1 "$(CI=1 bash "$script" "${work}/branch.yaml" 2>/dev/null | grep -c 'branch.yaml: 4:')"
check "a missing file is skipped" 0 "$(CI=1 rc "$script" "${work}/none.yaml")"
[ "$failures" -eq 0 ] || exit 1
echo "all check-branch-pins tests passed"
