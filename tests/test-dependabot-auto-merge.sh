#!/usr/bin/env bash
# Tests for the decision step of dependabot-auto-merge.yaml: only an all-patch update in
# gomod, npm, gradle or pip may turn auto-merge on. Usage: bash tests/test-dependabot-auto-merge.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
wf="${root}/.github/workflows/dependabot-auto-merge.yaml"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

yq -r '.jobs.auto-merge.steps[] | select(.id == "decide") | .run' "${wf}" > "${work}/step.sh"

failures=0
# expect NAME WANT UPDATES_JSON: WANT is the merge output (true or false).
expect() {
  local got
  : > "${work}/out"
  UPDATES="$3" GITHUB_OUTPUT="${work}/out" bash "${work}/step.sh" >/dev/null 2>&1 || true
  got="$(sed -n 's/^merge=//p' "${work}/out")"
  if [ "${got}" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: want merge=$2 got '${got}'"; failures=$((failures + 1)); fi
}
dep() { echo "{\"dependencyName\":\"x\",\"updateType\":\"version-update:semver-$1\",\"packageEcosystem\":\"$2\"}"; }

for eco in go_modules npm_and_yarn gradle pip; do
  expect "patch in ${eco} merges" true "[$(dep patch "${eco}")]"
done
expect "a group of patches merges" true "[$(dep patch npm_and_yarn),$(dep patch npm_and_yarn)]"
expect "minor does not merge" false "[$(dep minor go_modules)]"
expect "major does not merge" false "[$(dep major npm_and_yarn)]"
expect "a group with one minor does not merge" false "[$(dep patch npm_and_yarn),$(dep minor npm_and_yarn)]"
expect "patch in github_actions does not merge" false "[$(dep patch github_actions)]"
expect "patch in docker does not merge" false "[$(dep patch docker)]"
expect "a group with one docker patch does not merge" false "[$(dep patch gradle),$(dep patch docker)]"
expect "patch in an unknown ecosystem does not merge" false "[$(dep patch cargo)]"
expect "missing update type does not merge" false '[{"packageEcosystem":"npm_and_yarn"}]'
expect "missing ecosystem does not merge" false '[{"updateType":"version-update:semver-patch"}]'
expect "empty list does not merge" false '[]'
expect "empty value does not merge" false ''
expect "unparsable value does not merge" false 'not json'
expect "an object instead of a list does not merge" false "$(dep patch gradle)"

# The merge step runs only on a true decision, and only Dependabot branches of this repository.
test "$(yq -r '.jobs.auto-merge.steps[-1].if' "${wf}")" = "steps.decide.outputs.merge == 'true'" \
  || { echo "FAIL the merge step is not gated on the decision"; failures=$((failures + 1)); }
yq -r '.jobs.auto-merge.if' "${wf}" | grep -qF "github.actor == 'dependabot[bot]'" \
  || { echo "FAIL the job does not require the Dependabot actor"; failures=$((failures + 1)); }
yq -r '.jobs.auto-merge.if' "${wf}" | grep -qF "head.repo.full_name == github.repository" \
  || { echo "FAIL the job does not require a same-repository branch"; failures=$((failures + 1)); }
grep -q 'actions/checkout' "${wf}" \
  && { echo "FAIL the workflow checks out code"; failures=$((failures + 1)); }

[ "${failures}" -eq 0 ] && echo "all passed"
exit "${failures}"
