#!/usr/bin/env bash
# Weekly dependency roll-up for an organization: every repository's open Dependabot security
# alerts (repository, severity, package, age, link) and its Renovate Dependency Dashboard link,
# written as a Markdown job summary. Fails when a high or critical alert has been open longer
# than MAX_AGE_DAYS (7), or when a repository's alerts cannot be read: an unreadable repository
# is never counted as clean.
#
# Usage: dependency-rollup.sh
# Env:   GH_TOKEN     a token with "Dependabot alerts: read" (the workflow mints one from the
#                     release GitHub App); its absence of that permission fails the run, naming it
#        OWNER        the organization (default kubemoot)
#        REPOS        space-separated repository names (default: every non-archived repository
#                     of the organization the token can see)
#        MAX_AGE_DAYS the age past which a high or critical alert fails the run (default 7)
#        NOW          the current epoch seconds (default: the clock; for the tests)
#        SUMMARY_FILE where the Markdown goes (default $GITHUB_STEP_SUMMARY, else stdout)
# Exit:  0 nothing stale, 1 a high or critical alert older than MAX_AGE_DAYS, 2 a repository
#        could not be read (missing permission included).
# Needs gh and jq. Test: bash tests/test-dependency-rollup.sh
set -uo pipefail

OWNER="${OWNER:-kubemoot}"
MAX_AGE_DAYS="${MAX_AGE_DAYS:-7}"
NOW="${NOW:-$(date +%s)}"
SUMMARY_FILE="${SUMMARY_FILE:-${GITHUB_STEP_SUMMARY:-/dev/stdout}}"
DASHBOARD_TITLE="Dependency Dashboard"
PERMISSION_HINT="the token lacks the repository permission 'Dependabot alerts: read' (add it to the kubemoot-release-bot GitHub App and approve it for the organization)"

stale=0
unreadable=0
rows=""
notes=""

list_repos() {
  gh api --paginate "orgs/${OWNER}/repos?type=all&per_page=100" --jq '.[] | select(.archived | not) | .name'
}

# alerts REPO: one JSON object per open alert on stdout; returns 0 read, 3 disabled, 4 no permission, 5 other failure.
alerts() {
  local out err
  err="$(mktemp)"
  if out="$(gh api --paginate "repos/${OWNER}/$1/dependabot/alerts?state=open&per_page=100" \
    --jq '.[] | {number, severity: .security_advisory.severity, package: .dependency.package.name, created: .created_at, url: .html_url}' 2> "$err")"; then
    printf '%s\n' "$out"; rm -f "$err"; return 0
  fi
  if grep -qi 'disabled' "$err"; then rm -f "$err"; return 3; fi
  if grep -qiE 'not accessible by integration|403|forbidden' "$err"; then rm -f "$err"; return 4; fi
  cat "$err" >&2; rm -f "$err"; return 5
}

dashboard_link() {
  gh api "repos/${OWNER}/$1/issues?state=open&creator=renovate%5Bbot%5D&per_page=100" \
    --jq "[.[] | select(.title == \"${DASHBOARD_TITLE}\")][0].html_url // empty" 2> /dev/null || true
}

# row_for REPO ALERT_JSON: a Markdown table row; sets stale when the alert is high or critical and too old.
row_for() {
  local repo="$1" alert="$2" severity pkg days url number
  severity="$(jq -r '.severity' <<< "$alert")"
  pkg="$(jq -r '.package' <<< "$alert")"
  url="$(jq -r '.url' <<< "$alert")"
  number="$(jq -r '.number' <<< "$alert")"
  days="$(jq -r --argjson now "$NOW" '(($now - (.created | fromdateiso8601)) / 86400) | floor' <<< "$alert")"
  case "$severity" in
    high | critical) [ "$days" -gt "$MAX_AGE_DAYS" ] && stale=$((stale + 1)) ;;
  esac
  rows+="| ${repo} | ${severity} | ${pkg} | ${days} d | [#${number}](${url}) |"$'\n'
}

scan_repo() {
  local repo="$1" out rc line link
  out="$(alerts "$repo")"; rc=$?
  case "$rc" in
    0) while IFS= read -r line; do [ -z "$line" ] || row_for "$repo" "$line"; done <<< "$out" ;;
    3) notes+="- ${repo}: Dependabot alerts are disabled, so none could be read"$'\n' ;;
    4) unreadable=$((unreadable + 1)); notes+="- ${repo}: ${PERMISSION_HINT}"$'\n' ;;
    *) unreadable=$((unreadable + 1)); notes+="- ${repo}: the alerts could not be read"$'\n' ;;
  esac
  link="$(dashboard_link "$repo")"
  if [ -n "$link" ]; then dashboards+="- ${repo}: ${link}"$'\n'; else dashboards+="- ${repo}: no ${DASHBOARD_TITLE} issue found"$'\n'; fi
}

write_summary() {
  {
    echo "## Dependency roll-up for ${OWNER}"
    echo
    echo "Open Dependabot security alerts. A high or critical alert open more than ${MAX_AGE_DAYS} days fails this run."
    echo
    if [ -n "$rows" ]; then
      echo "| Repository | Severity | Package | Age | Alert |"
      echo "|---|---|---|---|---|"
      printf '%s' "$rows"
    else
      echo "No open alerts in the repositories that could be read."
    fi
    echo
    if [ -n "$notes" ]; then echo "### Could not be read"; echo; printf '%s' "$notes"; echo; fi
    echo "### Renovate dashboards"
    echo
    printf '%s' "$dashboards"
  } >> "$SUMMARY_FILE"
}

main() {
  local repos repo
  dashboards=""
  repos="${REPOS:-}"
  if [ -z "$repos" ]; then
    repos="$(list_repos)" || { echo "dependency-rollup: the repositories of ${OWNER} could not be listed" >&2; exit 2; }
  fi
  [ -n "$repos" ] || { echo "dependency-rollup: no repositories to read" >&2; exit 2; }
  for repo in $repos; do scan_repo "$repo"; done
  write_summary
  if [ "$unreadable" -gt 0 ]; then
    echo "dependency-rollup: ${unreadable} repositor(ies) could not be read; the first cause: ${PERMISSION_HINT} or a GitHub error (see the summary)" >&2
    exit 2
  fi
  if [ "$stale" -gt 0 ]; then
    echo "dependency-rollup: ${stale} high or critical alert(s) open more than ${MAX_AGE_DAYS} days" >&2
    exit 1
  fi
  echo "dependency-rollup: no high or critical alert older than ${MAX_AGE_DAYS} days"
}
main "$@"
