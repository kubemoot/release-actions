#!/usr/bin/env bash
# Records a dry run's verdict as a commit status on the commits a Publish Release run would
# publish, so release evidence is readable from the commit (the steward's preflight reads it).
#
# The verdict comes from the needs of the job that calls this: success when every job passed
# or was skipped and at least one passed; failure otherwise. A real publish records nothing:
# the caller runs this only on a dry run.
#
# Environment:
#   COMMITS     whitespace-separated commit SHAs (one per candidate commit being published)
#   NEEDS       the caller's toJSON(needs)
#   CONTEXT     the status context, for example release/dry-run
#   REQUIRED    optional whitespace-separated job names from NEEDS that must each be success; one
#               that is missing or not success makes the status failure, whatever else passed
#               (a skipped job never counts, since a reusable-workflow call reports success when
#               its inner job was skipped)
#   RUN_URL     the target_url of the status (the run's URL)
#   GH_TOKEN    a token with statuses: write; GH_REPO the OWNER/REPO (or GITHUB_REPOSITORY)
# Exit status: 0 recorded (or nothing to record on a failed run with no known commit),
#   1 the verdict could not be recorded, 64 usage.
set -euo pipefail

ok=success
bad=failure
for name in COMMITS NEEDS CONTEXT RUN_URL; do
  [ -n "${!name:-}" ] || [ "$name" = COMMITS ] || { echo "::error::${name} is required" >&2; exit 64; }
done
repo="${GH_REPO:-${GITHUB_REPOSITORY:-}}"
[ -n "$repo" ] || { echo "::error::GH_REPO or GITHUB_REPOSITORY is required" >&2; exit 64; }

# The verdict: every need passed or was skipped, and one passed.
failed="$(jq -r --arg ok "$ok" '[to_entries[] | select(.value.result != $ok and .value.result != "skipped") | .key] | join(", ")' <<<"$NEEDS")"
passed="$(jq -r --arg ok "$ok" '[to_entries[] | select(.value.result == $ok)] | length' <<<"$NEEDS")"
# Every required job must have run and passed.
missing=""
for job in ${REQUIRED:-}; do
  result="$(jq -r --arg j "$job" '.[$j].result // "missing"' <<<"$NEEDS")"
  [ "$result" = "$ok" ] || missing="${missing:+${missing}, }${job} (${result})"
done
failed="${failed}${missing:+${failed:+, }${missing}}"
state="$ok"
description="Publish Release dry run passed"
if [ -n "$failed" ] || [ "$passed" -eq 0 ]; then
  state="$bad"
  description="Publish Release dry run failed: ${failed:-no job passed}"
fi

mapfile -t commits < <(tr -s ' \t\n' '\n' <<<"${COMMITS:-}" | sort -u | sed '/^$/d')
if [ "${#commits[@]}" -eq 0 ]; then
  if [ "$state" = "$ok" ]; then
    echo "::error::the dry run passed but names no candidate commit; nothing recorded" >&2
    exit 1
  fi
  echo "::warning::the dry run failed before it resolved a candidate commit; nothing recorded"
  exit 0
fi

for sha in "${commits[@]}"; do
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::not a commit SHA: ${sha}" >&2; exit 1; }
  gh api "repos/${repo}/statuses/${sha}" \
    -f state="$state" -f context="$CONTEXT" -f description="${description:0:140}" -f target_url="$RUN_URL" >/dev/null
  echo "Recorded ${CONTEXT} ${state} on ${sha}: ${description}"
done
