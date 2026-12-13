#!/usr/bin/env bash
# The read-only gate of Publish Release: refuses to publish a commit unless the evidence the
# steward's release preflight (scripts/release-preflight.sh) checks is recorded on it as commit
# statuses, each one success:
#   staging              Staging passed on this exact commit
#   release/dry-run      the Publish Release dry run passed on it
#   release/walkthrough  the first-user walkthrough verdict, recorded by the steward
#   release/rehearsal    (a caller adds it) the post-publish rehearsals passed
# It reads statuses and nothing else: it records nothing, runs no rehearsal and starts no
# workflow. The newest status of a context counts, so a re-run that passed after a failure
# satisfies it. A pending, failed or missing status refuses with the context, its state and a
# link; every missing context is listed in one pass. A dry run (DRY_RUN=true) only reports
# what a real run would refuse, since the dry run is what records release/dry-run and the
# walkthrough comes after it.
#
# Environment:
#   COMMIT     the commit about to be published (40 hex characters)
#   CONTEXTS   space-separated status contexts (default: staging release/dry-run release/walkthrough)
#   DRY_RUN    true: report, never refuse
#   GH_TOKEN   a token with statuses: read; GH_REPO or GITHUB_REPOSITORY (OWNER/REPO)
#   GITHUB_API_URL  default https://api.github.com
# Uses curl, not the gh CLI, which the self-hosted runners do not carry.
# Exit status: 0 every context is success (or a dry run), 1 refused, 2 the statuses could not
# be read (fail closed), 64 usage. Tested by tests/test-require-release-evidence.sh.
set -euo pipefail

sha="${COMMIT:-}"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "require-release-evidence: COMMIT must be 40 hex characters" >&2; exit 64; }
repo="${GH_REPO:-${GITHUB_REPOSITORY:-}}"
[ -n "$repo" ] || { echo "require-release-evidence: GH_REPO or GITHUB_REPOSITORY must name the repository" >&2; exit 64; }
[ -n "${GH_TOKEN:-}" ] || { echo "require-release-evidence: GH_TOKEN must be set" >&2; exit 64; }
contexts="${CONTEXTS:-staging release/dry-run release/walkthrough}"

# The combined status lists the newest status of each context.
body="$(curl -fsS --retry 3 --retry-all-errors \
  -H "Authorization: Bearer ${GH_TOKEN}" -H "Accept: application/vnd.github+json" \
  "${GITHUB_API_URL:-https://api.github.com}/repos/${repo}/commits/${sha}/status?per_page=100")" || {
  echo "::error::The statuses of ${sha} could not be read; refusing to publish" >&2
  exit 2
}
jq -e '(.statuses | type) == "array" and (.total_count // 0) <= (.statuses | length)' <<<"$body" >/dev/null 2>&1 || {
  echo "::error::The statuses of ${sha} could not be read completely; refusing to publish" >&2
  exit 2
}

missing=0
level=error
[ "${DRY_RUN:-false}" != true ] || level=warning
for context in $contexts; do
  row="$(jq -r --arg c "$context" '[.statuses[] | select(.context == $c)] | first | if . then "\(.state) \(.target_url // "")" else "none" end' <<<"$body")"
  state="${row%% *}"
  url=""
  [ "$row" = "$state" ] || url="${row#* }"
  if [ "$state" = success ]; then
    echo "ok   ${context} on ${sha:0:7}: ${url}"
    continue
  fi
  missing=$((missing + 1))
  echo "::${level}::${context} is ${state} on ${sha}${url:+ (${url})}. Run the release preflight (scripts/release-preflight.sh) and settle every check before publishing."
done

if [ "$missing" -eq 0 ]; then exit 0; fi
if [ "${DRY_RUN:-false}" = true ]; then
  echo "A real run would refuse: ${missing} release check(s) not recorded as success on ${sha:0:7}."
  exit 0
fi
exit 1
