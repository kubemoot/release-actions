#!/usr/bin/env bash
# Tests for the Renovate job of dependabot-auto-merge.yaml: only a patch update or a security fix
# may turn auto-merge on, never while a release sitting is under way, never for a pull request
# that touches a workflow or an action. Usage: bash tests/test-renovate-auto-merge.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
wf="${root}/.github/workflows/dependabot-auto-merge.yaml"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

yq -r '.jobs.renovate-auto-merge.steps[] | select(.id == "decide") | .run' "${wf}" > "${work}/step.sh"

failures=0
# expect NAME WANT LABELS_JSON FILES [SITTING]: WANT is the merge output (true or false).
expect() {
  local got
  : > "${work}/out"
  LABELS="$3" FILES="$4" SITTING="${5:-}" GITHUB_OUTPUT="${work}/out" bash "${work}/step.sh" > /dev/null 2>&1 || true
  got="$(sed -n 's/^merge=//p' "${work}/out")"
  if [ "${got}" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: want merge=$2 got '${got}'"; failures=$((failures + 1)); fi
}
src=$'go.mod\ngo.sum'

expect "a patch update merges" true '["dependencies","update-patch"]' "${src}"
expect "a patch update with a trailing newline in the files merges" true '["update-patch"]' "${src}"$'\n'
expect "a minor update does not merge" false '["dependencies","update-minor"]' "${src}"
expect "a major update does not merge" false '["dependencies","update-major"]' "${src}"
expect "a patch and minor mix does not merge" false '["update-patch","update-minor"]' "${src}"
expect "a patch and major mix does not merge" false '["update-patch","update-major"]' "${src}"
expect "a patch and other mix does not merge" false '["update-patch","update-other"]' "${src}"
expect "a digest or pin update does not merge" false '["update-other"]' "${src}"
expect "a security fix merges" true '["dependencies","security"]' "${src}"
expect "a security fix that is also a minor update merges" true '["security","update-minor"]' "${src}"
expect "a security fix that is also a patch update merges" true '["security","update-patch"]' "${src}"
expect "a security fix that is a major update does not merge" false '["security","update-major"]' "${src}"
expect "no labels does not merge" false '[]' "${src}"
expect "only the dependencies label does not merge" false '["dependencies"]' "${src}"
expect "an unrelated label does not merge" false '["update-patched"]' "${src}"

# Workflows and actions are the steward's admin merge.
expect "a patch update touching a workflow does not merge" false '["update-patch"]' $'go.mod\n.github/workflows/ci.yaml'
expect "a patch update touching an action does not merge" false '["update-patch"]' $'.github/actions/setup/action.yml'
expect "a security fix touching a workflow does not merge" false '["security"]' $'.github/workflows/ci.yaml'
expect "a rename away from a workflow does not merge" false '["update-patch"]' $'go.mod\n.github/workflows/old.yaml'
expect "a file that only resembles a workflow path merges" true '["update-patch"]' $'docs/.github/workflows-notes.md\n.github/workflows-notes.md'
expect "other files under .github merge" true '["update-patch"]' $'.github/dependabot.yml\n.github/CODEOWNERS'

# Freeze: a non-empty RELEASE_SITTING stops every merge.
expect "a patch update during a sitting does not merge" false '["update-patch"]' "${src}" "2026-12-12 release"
expect "a security fix during a sitting does not merge" false '["security"]' "${src}" "1"
expect "a blank sitting value counts as empty and merges" true '["update-patch"]' "${src}" "  "

# Anything the step cannot read never merges.
expect "no files does not merge" false '["update-patch"]' ''
expect "whitespace files does not merge" false '["update-patch"]' $'\n  \n'
expect "unparsable labels do not merge" false 'not json' "${src}"
expect "empty labels do not merge" false '' "${src}"
expect "an object instead of a list does not merge" false '{"update-patch":true}' "${src}"
expect "a string instead of a list does not merge" false '"update-patch"' "${src}"

# The labels count only when Renovate wrote them: the trust step drops a label a person added.
yq -r '.jobs.renovate-auto-merge.steps[] | select(.id == "trust") | .run' "${wf}" > "${work}/trust.sh"
# trusted NAME WANT LABELS_JSON EVENTS_JSON: WANT is the labels output.
trusted() {
  local got
  : > "${work}/out"
  LABELS="$3" EVENTS="$4" GITHUB_OUTPUT="${work}/out" bash "${work}/trust.sh" > /dev/null 2>&1 || true
  got="$(sed -n 's/^labels=//p' "${work}/out")"
  if [ "${got}" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: want labels=$2 got '${got}'"; failures=$((failures + 1)); fi
}
ev() { echo "{\"event\":\"$1\",\"label\":\"$2\",\"actor\":\"$3\"}"; }
bot='renovate[bot]'
trusted "a label Renovate added is kept" '["update-patch"]' '["update-patch"]' "[$(ev labeled update-patch "${bot}")]"
trusted "a label a person added is refused" '[]' '["update-patch"]' "[$(ev labeled update-patch someone)]"
trusted "a person's security label beside Renovate's patch label is refused" '["update-patch"]' '["update-patch","security"]' "[$(ev labeled update-patch "${bot}"),$(ev labeled security someone)]"
trusted "a label a person re-added after Renovate removed it is refused" '[]' '["update-patch"]' "[$(ev labeled update-patch "${bot}"),$(ev unlabeled update-patch someone),$(ev labeled update-patch someone)]"
trusted "a label Renovate re-added after a person removed it is kept" '["update-patch"]' '["update-patch"]' "[$(ev labeled update-patch "${bot}"),$(ev unlabeled update-patch someone),$(ev labeled update-patch "${bot}")]"
trusted "a label with no event is refused" '[]' '["update-patch"]' '[]'
trusted "unparsable labels give none" '[]' 'not json' '[]'
trusted "unparsable events give none" '[]' '["update-patch"]' 'not json'

# Structural guards for the properties the Scorecard checks and the safety rules rely on.
fail() { echo "FAIL $1"; failures=$((failures + 1)); }
job='.jobs.renovate-auto-merge'
step_if="$(yq -r "${job}.steps[] | select(.name == \"Enable auto-merge\") | .if" "${wf}")"
step_run="$(yq -r "${job}.steps[] | select(.name == \"Enable auto-merge\") | .run" "${wf}")"
[ "${step_if}" = "steps.decide.outputs.merge == 'true'" ] || fail "the merge step is not gated on the decision"
grep -qF 'gh pr merge --auto --rebase' <<< "${step_run}" || fail "the merge step does not enable auto-merge with rebase"
job_if="$(yq -r "${job}.if" "${wf}")"
grep -qF "github.event.pull_request.user.login == 'renovate[bot]'" <<< "${job_if}" || fail "the job does not require a Renovate pull request"
grep -qF "github.event.sender.login == 'renovate[bot]'" <<< "${job_if}" || fail "the job does not require Renovate as the event sender"
grep -qF "github.event.pull_request.user.type == 'Bot'" <<< "${job_if}" || fail "the job does not require a bot author"
merge_env="$(yq -r "${job}.steps[] | select(.name == \"Enable auto-merge\") | .env.HEAD_SHA" "${wf}")"
# shellcheck disable=SC2016 # workflow expressions, not shell variables
[ "${merge_env}" = '${{ github.event.pull_request.head.sha }}' ] || fail "the merge does not read the decided head sha"
# shellcheck disable=SC2016 # workflow expressions, not shell variables
grep -qF -- '--match-head-commit "${HEAD_SHA}"' <<< "${step_run}" || fail "the merge is not pinned to the decided head commit"
grep -qF "head.repo.full_name == github.repository" <<< "${job_if}" || fail "the job does not require a same-repository branch"
sitting="$(yq -r "${job}.steps[] | select(.id == \"decide\") | .env.SITTING" "${wf}")"
# shellcheck disable=SC2016 # a workflow expression, not a shell variable
[ "${sitting}" = '${{ vars.RELEASE_SITTING }}' ] || fail "the decision does not read vars.RELEASE_SITTING"
dep_if="$(yq -r '.jobs.auto-merge.if' "${wf}")"
grep -qF "vars.RELEASE_SITTING == ''" <<< "${dep_if}" || fail "the Dependabot job does not stop during a release sitting"
[ "$(grep -c '^name:' "${wf}")" = 1 ] || fail "the workflow has more than one top-level name key"
grep -q 'actions/checkout' "${wf}" && fail "the workflow checks out code"
[ "$(yq -o=json -I=0 "${job}.permissions" "${wf}")" = '{"contents":"write","pull-requests":"write"}' ] || fail "job permissions are not exactly contents and pull-requests write"
[ "$(yq -r '.permissions | length' "${wf}")" = 0 ] || fail "top-level permissions are not empty"
[ "$(yq -r "${job}.steps[] | select(has(\"uses\")) | .uses" "${wf}" | wc -l)" = 0 ] || fail "the Renovate job runs an action instead of the gh cli"

[ "${failures}" -eq 0 ] && echo "all passed"
exit "${failures}"
