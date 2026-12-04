#!/usr/bin/env bash
# Tests for the decision step of dependabot-auto-merge.yaml: only an all-patch or all-minor
# (or a mix) update in gomod, npm, gradle or pip may turn auto-merge on. Usage: bash tests/test-dependabot-auto-merge.sh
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
full='{"dependencyName":"x","dependencyType":"direct:production","updateType":"version-update:semver-patch","directory":"/","packageEcosystem":"npm_and_yarn","prevVersion":"1.0.0","newVersion":"1.0.1","dependencyGroup":"npm"}'
expect "a full metadata entry merges" true "[${full}]"
expect "an empty update type in a group does not merge" false "[${full},{\"dependencyName\":\"y\",\"updateType\":\"\",\"packageEcosystem\":\"npm_and_yarn\"}]"
dep() { echo "{\"dependencyName\":\"x\",\"updateType\":\"version-update:semver-$1\",\"packageEcosystem\":\"$2\"}"; }

for eco in go_modules npm_and_yarn gradle pip; do
  expect "patch in ${eco} merges" true "[$(dep patch "${eco}")]"
done
expect "a group of patches merges" true "[$(dep patch npm_and_yarn),$(dep patch npm_and_yarn)]"
for eco in go_modules npm_and_yarn gradle pip; do
  expect "minor in ${eco} merges" true "[$(dep minor "${eco}")]"
done
expect "a group of patches and minors merges" true "[$(dep patch npm_and_yarn),$(dep minor npm_and_yarn)]"
expect "major does not merge" false "[$(dep major npm_and_yarn)]"
expect "a group with one major does not merge" false "[$(dep patch npm_and_yarn),$(dep major npm_and_yarn)]"
expect "a group with a minor and a major does not merge" false "[$(dep minor gradle),$(dep major gradle)]"
expect "minor in github_actions does not merge" false "[$(dep minor github_actions)]"
expect "minor in docker does not merge" false "[$(dep minor docker)]"
expect "a group with one docker minor does not merge" false "[$(dep minor gradle),$(dep minor docker)]"
expect "an unknown update type does not merge" false "[$(dep prerelease npm_and_yarn)]"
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

# Structural guards for the properties the Scorecard checks and the safety rules rely on.
fail() { echo "FAIL $1"; failures=$((failures + 1)); }
step_if="$(yq -r '.jobs.auto-merge.steps[] | select(.name == "Enable auto-merge") | .if' "${wf}")"
step_run="$(yq -r '.jobs.auto-merge.steps[] | select(.name == "Enable auto-merge") | .run' "${wf}")"
[ "${step_if}" = "steps.decide.outputs.merge == 'true'" ] || fail "the merge step is not gated on the decision"
grep -qF 'gh pr merge --auto --rebase' <<<"${step_run}" || fail "the merge step does not enable auto-merge with rebase"
job_if="$(yq -r '.jobs.auto-merge.if' "${wf}")"
grep -qF "github.event.pull_request.user.login == 'dependabot[bot]'" <<<"${job_if}" || fail "the job does not require a Dependabot pull request"
grep -qF "head.repo.full_name == github.repository" <<<"${job_if}" || fail "the job does not require a same-repository branch"
grep -q 'actions/checkout' "${wf}" && fail "the workflow checks out code"
[ "$(yq -r '.permissions | length' "${wf}")" = 0 ] || fail "top-level permissions are not empty"
[ "$(yq -o=json -I=0 '.jobs.auto-merge.permissions' "${wf}")" = '{"contents":"write","pull-requests":"write"}' ] || fail "job permissions are not exactly contents and pull-requests write"
unpinned="$(yq -r '.. | select(has("uses")) | .uses' "${wf}" 2>/dev/null | grep -Ev '@[0-9a-f]{40}$' || true)"
[ -z "${unpinned}" ] || fail "an action is not pinned to a commit sha: ${unpinned}"
[ "$(yq -r '.jobs.auto-merge.steps[] | select(has("uses")) | .uses' "${wf}" | grep -c '^\./')" = 0 ] || fail "a step runs a local action from the checkout"

[ "${failures}" -eq 0 ] && echo "all passed"
exit "${failures}"
