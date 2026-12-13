#!/usr/bin/env bash
# Tests require-release-evidence/require-release-evidence.sh with a stub curl that serves a
# fixture combined-status document.
# Usage: bash tests/test-require-release-evidence.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../require-release-evidence/require-release-evidence.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
mkdir -p "${scratch}/bin"
fail=0
sha="$(printf 'a%.0s' {1..40})"

# The stub prints the fixture, or fails like curl -f when there is none; it logs the URL.
cat > "${scratch}/bin/curl" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do case "$arg" in http*) echo "$arg" >> "${CURL_LOG}" ;; esac; done
[ -f "${FIXTURE}" ] || exit 22
cat "${FIXTURE}"
STUB
chmod +x "${scratch}/bin/curl"

# status CONTEXT STATE: one status object; fixture ENTRIES: the combined status of them.
status() { printf '{"context":"%s","state":"%s","target_url":"https://example/%s"}' "$1" "$2" "${1//\//-}"; }
fixture() { # fixture STATUS...: newest first, like the API
  local joined
  joined="$(IFS=,; echo "$*")"
  printf '{"total_count":%d,"statuses":[%s]}' "$#" "$joined" > "${scratch}/fixture.json"
}

# expect NAME WANT_EXIT [OUTPUT_PATTERN]: runs the gate; the environment passes through.
expect() {
  local name="$1" want="$2" pattern="${3:-}" got=0
  : > "${scratch}/curl.log"
  PATH="${scratch}/bin:${PATH}" FIXTURE="${scratch}/fixture.json" CURL_LOG="${scratch}/curl.log" \
    GH_TOKEN=t GH_REPO=o/r COMMIT="${COMMIT-$sha}" bash "$script" >"${scratch}/out" 2>&1 || got=$?
  if [ "$got" -ne "$want" ]; then echo "FAIL ${name} (exit ${got}, want ${want})"; sed 's/^/     /' "${scratch}/out"; fail=1; return; fi
  if [ -n "$pattern" ] && ! grep -qF -- "$pattern" "${scratch}/out"; then echo "FAIL ${name} (output lacks: ${pattern})"; fail=1; return; fi
  echo "ok   ${name}"
}

# assert NAME COMMAND...: ok when the command succeeds.
assert() {
  local name="$1"; shift
  if "$@"; then echo "ok   ${name}"; else echo "FAIL ${name}"; fail=1; fi
}
# shellcheck disable=SC2329  # called through assert
line_count_is_one() { [ "$(wc -l < "${scratch}/curl.log")" -eq 1 ]; }

fixture "$(status staging success)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "all three recorded as success passes" 0 "ok   release/walkthrough"
assert "it reads the commit's statuses" grep -qF "/repos/o/r/commits/${sha}/status" "${scratch}/curl.log"
assert "it makes one read" line_count_is_one

fixture "$(status staging success)" "$(status release/dry-run success)"
expect "a missing walkthrough refuses" 1 "release/walkthrough is none"

fixture "$(status staging success)" "$(status release/walkthrough success)"
expect "a missing dry run refuses" 1 "release/dry-run is none"

fixture "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "a missing Staging refuses" 1 "staging is none"

fixture "$(status staging failure)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "a failed status refuses and names its state and link" 1 "staging is failure on ${sha} (https://example/staging)"

fixture "$(status staging success)" "$(status release/dry-run pending)" "$(status release/walkthrough success)"
expect "a pending status refuses" 1 "release/dry-run is pending"

fixture "$(status staging error)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "an error status refuses" 1 "staging is error"

fixture "$(status staging success)" "$(status staging failure)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "the newest status of a context counts (newest first)" 0

fixture "$(status staging failure)" "$(status staging success)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
expect "a newer failure beats an older success" 1 "staging is failure"

fixture "$(status staging failure)" "$(status release/dry-run failure)" "$(status release/walkthrough failure)"
expect "every refused context is listed in one pass" 1 "release/walkthrough is failure"
assert "the first refusals are listed too" grep -qF "release/dry-run is failure" "${scratch}/out"

fixture "$(status staging success)" "$(status release/dry-run success)" "$(status release/walkthrough success)"
CONTEXTS="staging release/dry-run release/walkthrough release/rehearsal" expect "a context a caller adds must be recorded" 1 "release/rehearsal is none"
fixture "$(status staging success)" "$(status release/dry-run success)" "$(status release/walkthrough success)" "$(status release/rehearsal success)"
CONTEXTS="staging release/dry-run release/walkthrough release/rehearsal" expect "a context a caller adds passes when recorded" 0
CONTEXTS="staging" expect "the caller chooses the contexts" 0
fixture "$(status release/dry-run success)"
CONTEXTS="release/dry-run" expect "a context alone passes" 0

fixture "$(status staging failure)"
DRY_RUN=true expect "a dry run reports and does not refuse" 0 "A real run would refuse: 3 release check(s)"
assert "a dry run reports warnings, not errors" grep -qF "::warning::staging is failure" "${scratch}/out"

rm -f "${scratch}/fixture.json"
expect "unreadable statuses fail closed" 2 "could not be read"
printf '{"message":"Not Found"}' > "${scratch}/fixture.json"
expect "an answer without statuses fails closed" 2 "could not be read completely"
printf '{"total_count":150,"statuses":[]}' > "${scratch}/fixture.json"
expect "a truncated answer fails closed" 2 "could not be read completely"
DRY_RUN=true expect "a dry run also fails closed on unreadable statuses" 2

COMMIT="abc" expect "a short commit is a usage error" 64
COMMIT="" expect "an empty commit is a usage error" 64

exit "$fail"
