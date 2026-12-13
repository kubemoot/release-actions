#!/usr/bin/env bash
# Tests for .github/scripts/dependency-rollup.sh with a fake gh that answers from files in $STUB.
# Usage: bash tests/test-dependency-rollup.sh   (exit 0 = all passed)
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
script="${root}/.github/scripts/dependency-rollup.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${work}/bin"
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi; }
has() { if grep -qF -- "$2" <<< "$3"; then echo "ok   $1"; else echo "FAIL $1: [$2] not in the output"; failures=$((failures + 1)); fi; }
nothas() { if grep -qF -- "$2" <<< "$3"; then echo "FAIL $1: [$2] is in the output"; failures=$((failures + 1)); else echo "ok   $1"; fi; }
hasnot() { if grep -qF -- "$2" <<< "$3"; then echo "FAIL $1: [$2] is in the output"; failures=$((failures + 1)); else echo "ok   $1"; fi; }

# The fake gh: org listing from repos, alerts from alerts.<repo> (already one JSON object per line) or
# fail with the text of alerts.<repo>.err on stderr, dashboards from dash.<repo>.
cat > "${work}/bin/gh" << 'SH'
#!/usr/bin/env bash
route=""
for a in "$@"; do case "$a" in orgs/* | repos/* | installation/*) route="$a" ;; esac; done
repo="${route#repos/*/}"; repo="${repo%%/*}"
case "$route" in
  installation/*)
    if [ -f "$STUB/installed" ]; then names="$(cat "$STUB/installed")"; else names="$(cat "$STUB/repos" 2> /dev/null)"; fi
    printf '%s\n' "$names" | grep -v '^$' ; exit 0 ;;
  orgs/*) cat "$STUB/repos" 2> /dev/null || exit 1 ;;
  */dependabot/alerts*)
    if [ -f "$STUB/alerts.$repo.err" ]; then cat "$STUB/alerts.$repo.err" >&2; exit 1; fi
    cat "$STUB/alerts.$repo" 2> /dev/null; exit 0 ;;
  */issues*) cat "$STUB/dash.$repo" 2> /dev/null; exit 0 ;;
esac
SH
chmod +x "${work}/bin/gh"

now=1797000000   # 2026-12-11T..., fixed
iso() { date -u -d "@$(( now - $1 * 86400 ))" +%Y-%m-%dT%H:%M:%SZ; }
alert() { echo "{\"number\":$1,\"severity\":\"$2\",\"package\":\"$3\",\"created\":\"$(iso "$4")\",\"url\":\"https://github.com/kubemoot/x/security/dependabot/$1\"}"; }
scenario() { STUB="${work}/$1"; rm -rf "${STUB}"; mkdir -p "${STUB}"; export STUB; printf 'kubemoot\ncrews\n' > "${STUB}/repos"; : > "${work}/summary"; }
run() { PATH="${work}/bin:${PATH}" NOW="${now}" SUMMARY_FILE="${work}/summary" bash "${script}" 2>&1; }

scenario clean
echo "https://github.com/kubemoot/kubemoot/issues/1" > "${STUB}/dash.kubemoot"
out=$(run); rc=$?
check "no alerts exits 0" 0 "${rc}"
has "no alerts says so" "No open alerts" "$(cat "${work}/summary")"
has "the dashboard link is listed" "- kubemoot: https://github.com/kubemoot/kubemoot/issues/1" "$(cat "${work}/summary")"
has "a repository without a dashboard is said so" "- crews: no Dependency Dashboard issue found" "$(cat "${work}/summary")"

scenario fresh
{ alert 1 critical golang.org/x/net 3; alert 2 high lodash 7; alert 3 low minimist 90; alert 4 medium foo 400; } > "${STUB}/alerts.kubemoot"
out=$(run); rc=$?
check "a fresh critical, a 7 day high, an old low and an old medium exit 0" 0 "${rc}"
sum="$(cat "${work}/summary")"
has "the row lists repository, severity, package and age" "| kubemoot | critical | golang.org/x/net | 3 d |" "${sum}"
has "the row links the alert" "[#1](https://github.com/kubemoot/x/security/dependabot/1)" "${sum}"
has "an old low alert is listed" "| kubemoot | low | minimist | 90 d |" "${sum}"

scenario staleHigh
alert 5 high lodash 8 > "${STUB}/alerts.crews"
out=$(run); rc=$?
check "a high alert open 8 days exits 1" 1 "${rc}"
has "the failure is explained" "1 high or critical alert(s) open more than 7 days" "${out}"
has "the stale alert is still in the summary" "| crews | high | lodash | 8 d |" "$(cat "${work}/summary")"

scenario staleCritical
alert 6 critical openssl 30 > "${STUB}/alerts.kubemoot"
run > /dev/null; check "a critical alert open 30 days exits 1" 1 "$?"

scenario staleMedium
alert 7 medium foo 30 > "${STUB}/alerts.kubemoot"
run > /dev/null; check "a medium alert open 30 days exits 0" 0 "$?"

scenario nopermission
echo "gh: Resource not accessible by integration (HTTP 403)" > "${STUB}/alerts.kubemoot.err"
out=$(run); rc=$?
check "a missing permission exits 2, never 0" 2 "${rc}"
has "the missing permission is named" "Dependabot alerts: read" "${out}"
has "the summary names the repository that could not be read" "- kubemoot: the token lacks the repository permission" "$(cat "${work}/summary")"

scenario nopermissionAndStale
echo "HTTP 403: Forbidden" > "${STUB}/alerts.kubemoot.err"
alert 8 critical x 30 > "${STUB}/alerts.crews"
run > /dev/null; check "an unreadable repository wins over a stale alert elsewhere" 2 "$?"

scenario disabled
echo "gh: Dependabot alerts are disabled for this repository. (HTTP 403)" > "${STUB}/alerts.crews.err"
out=$(run); rc=$?
check "a repository with alerts disabled exits 0" 0 "${rc}"
has "alerts disabled is shown in the summary" "- crews: Dependabot alerts are disabled" "$(cat "${work}/summary")"

scenario othererror
echo "gh: HTTP 502 Bad Gateway" > "${STUB}/alerts.kubemoot.err"
run > /dev/null; check "another failure exits 2" 2 "$?"

scenario nolist
rm "${STUB}/repos"
out=$(run); check "an organization that cannot be listed exits 2" 2 "$?"

scenario emptylist
: > "${STUB}/repos"
run > /dev/null; check "an organization with no repositories exits 2, never 0" 2 "$?"

scenario missingInstall
printf 'kubemoot\n' > "${STUB}/installed"
alert 11 low x 1 > "${STUB}/alerts.kubemoot"
out=$(run); rc=$?
check "a repository the app is not installed on exits 2" 2 "${rc}"
has "the missing repository is named on stderr" "not installed on: crews" "${out}"
has "the summary names the missing repository" "- crews: the GitHub App is not installed" "$(cat "${work}/summary")"
has "stderr gives the missing repository its own cause" "- crews: the GitHub App is not installed" "${out}"
nothas "stderr does not blame the token's permission for a missing install" "the token lacks" "${out}"
has "the summary states the repositories covered" "Repositories covered (1): kubemoot" "$(cat "${work}/summary")"
has "the covered repository is still read" "| kubemoot | low | x | 1 d |" "$(cat "${work}/summary")"

scenario twoMissing
printf 'kubemoot\n' > "${STUB}/installed"; printf 'kubemoot\ncrews\ninfra\n' > "${STUB}/repos"
out=$(run); has "every missing repository is named" "not installed on: crews infra" "${out}"

scenario installListFails
printf 'kubemoot\ncrews\n' > "${STUB}/repos"
cat > "${work}/bin/gh.real" < "${work}/bin/gh"
sed -i 's#^  installation/\*)#  installation/*) exit 1 ;;\n  installation_unused/*)#' "${work}/bin/gh"
run > /dev/null; check "an installation list that cannot be read exits 2" 2 "$?"
cp "${work}/bin/gh.real" "${work}/bin/gh"; rm "${work}/bin/gh.real"

scenario allCovered
out=$(run); has "all covered lists both repositories" "Repositories covered (2): kubemoot crews" "$(cat "${work}/summary")"

scenario repoOverride
alert 9 critical x 30 > "${STUB}/alerts.crews"
out=$(PATH="${work}/bin:${PATH}" NOW="${now}" SUMMARY_FILE="${work}/summary" REPOS="kubemoot" bash "${script}" 2>&1); rc=$?
check "REPOS limits what is read" 0 "${rc}"
hasnot "a repository outside REPOS is not listed" "crews" "$(cat "${work}/summary")"

scenario maxage
alert 10 high x 3 > "${STUB}/alerts.kubemoot"
PATH="${work}/bin:${PATH}" NOW="${now}" SUMMARY_FILE="${work}/summary" MAX_AGE_DAYS=2 bash "${script}" > /dev/null 2>&1
check "MAX_AGE_DAYS lowers the limit" 1 "$?"

# Structural guards on the workflow.
wf="${root}/.github/workflows/dependency-rollup.yaml"
fail() { echo "FAIL $1"; failures=$((failures + 1)); }
[ "$(yq -o=json -I=0 '.permissions' "${wf}")" = '{"contents":"read"}' ] || fail "workflow permissions are not exactly contents: read"
[ "$(yq -r '.jobs.rollup.permissions // "none"' "${wf}")" = "none" ] || fail "the job widens the workflow permissions"
[ "$(yq -r '.on | keys | sort | join(",")' "${wf}")" = "schedule,workflow_dispatch" ] || fail "triggers are not exactly schedule and workflow_dispatch"
mint="$(yq -o=json -I=0 '.jobs.rollup.steps[] | select(.id == "token") | .with' "${wf}")"
# shellcheck disable=SC2016 # workflow expressions, not shell variables
[ "$(jq -r '."app-id"' <<< "${mint}")" = '${{ vars.RELEASE_APP_ID }}' ] || fail "the token is not minted from vars.RELEASE_APP_ID"
# shellcheck disable=SC2016 # workflow expressions, not shell variables
[ "$(jq -r '."private-key"' <<< "${mint}")" = '${{ secrets.RELEASE_APP_PRIVATE_KEY }}' ] || fail "the token is not minted from the release key secret"
[ "$(jq -r '.owner' <<< "${mint}")" = 'kubemoot' ] || fail "the token is not scoped to the kubemoot owner"
[ "$(jq -r '."permission-vulnerability-alerts"' <<< "${mint}")" = 'read' ] || fail "the token does not ask for vulnerability-alerts: read"
[ "$(jq -r 'keys | map(select(startswith("permission-"))) | length' <<< "${mint}")" = 1 ] || fail "the token asks for more than one permission"
unpinned="$(yq -r '.. | select(has("uses")) | .uses' "${wf}" 2> /dev/null | grep -Ev '@[0-9a-f]{40}$' || true)"
[ -z "${unpinned}" ] || fail "an action is not pinned to a commit sha: ${unpinned}"
grep -q 'actions/checkout' "${wf}" || fail "the workflow does not check out the script"

[ "${failures}" -eq 0 ] && echo "all passed"
exit "${failures}"
