#!/usr/bin/env bash
# Runs the "Check the inputs" step of .github/workflows/build-arm64-image.yaml as the runner would,
# with the inputs callers really pass (a prepare script under .github/scripts), so the check is
# tested against real paths and not only its own examples.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}

step="${work}/check.sh"
yq -r '.jobs.build.steps[] | select(.name == "Check the inputs") | .run' \
  "${here}/.github/workflows/build-arm64-image.yaml" > "$step"
[ -s "$step" ] || { echo "FAIL the Check the inputs step was not found"; exit 1; }

mkdir -p "${work}/repo/.github/scripts" "${work}/repo/scripts"
touch "${work}/repo/.github/scripts/arm64-prepare-go.sh" "${work}/repo/scripts/prepare.sh"

# verdict PREPARE: runs the step from the caller's checkout with only PREPARE varied.
verdict() {
  (cd "${work}/repo" && NAME=moot-store GO_VERSION_FILE="" PYTHON_VERSION="" DOWNLOAD="" \
    PREPARE="$1" PREPARE_ARGS="" BUILD_ARGS="" CONTEXT="" bash "$step" >/dev/null 2>&1) \
    && echo pass || echo refused
}

check "a prepare script under .github/scripts passes" pass "$(verdict .github/scripts/arm64-prepare-go.sh)"
check "a prepare script under scripts passes" pass "$(verdict scripts/prepare.sh)"
check "a path climbing out with .. is refused" refused "$(verdict .github/../../etc/passwd)"
check "a path starting with .. is refused" refused "$(verdict ../prepare.sh)"
check "an absolute path is refused" refused "$(verdict /etc/passwd)"
check "a path with a space is refused" refused "$(verdict 'scripts/a b.sh')"
check "a missing script is refused" refused "$(verdict .github/scripts/none.sh)"

if [ "$failures" -gt 0 ]; then
  echo "${failures} test(s) failed"
  exit 1
fi
echo "all arm64 input check tests passed"
