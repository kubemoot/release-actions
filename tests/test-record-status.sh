#!/usr/bin/env bash
# Tests record-status/record-status.sh with a stub gh that logs its arguments.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../record-status/record-status.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
mkdir -p "${scratch}/bin"
cat > "${scratch}/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${GH_LOG}"
STUB
chmod +x "${scratch}/bin/gh"
fail=0
ok=success
bad=failure
sha_a=$(printf 'a%.0s' {1..40})
sha_b=$(printf 'b%.0s' {1..40})
passed="{\"p\":{\"result\":\"${ok}\"},\"q\":{\"result\":\"skipped\"}}"
broken="{\"p\":{\"result\":\"${ok}\"},\"q\":{\"result\":\"${bad}\"}}"
idle='{"q":{"result":"skipped"}}'

# run NAME WANT_EXIT WANT_LINES NEEDS COMMITS [GREP]: calls the script (REQUIRED from the
# environment); counts the gh calls.
run() {
  local name="$1" want="$2" lines="$3" needs="$4" commits="$5" pattern="${6:-}" got n
  : > "${scratch}/log"
  PATH="${scratch}/bin:${PATH}" GH_LOG="${scratch}/log" GH_REPO=o/r NEEDS="$needs" COMMITS="$commits" \
    CONTEXT=release/dry-run RUN_URL=https://example/run/1 bash "$script" >/dev/null 2>&1
  got=$?
  n=$(wc -l < "${scratch}/log")
  if [ "$got" -eq "$want" ] && [ "$n" -eq "$lines" ] && { [ -z "$pattern" ] || grep -q -- "$pattern" "${scratch}/log"; }; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name} (exit ${got} want ${want}, calls ${n} want ${lines})"; fail=1
  fi
}

run "a passed run records success with the run URL" 0 1 "$passed" "$sha_a" "state=${ok}.*target_url=https://example/run/1"
run "a failed job records failure" 0 1 "$broken" "$sha_a" "state=${bad}"
run "a run where nothing passed records failure" 0 1 "$idle" "$sha_a" "state=${bad}"
run "every commit of a multi-commit publish is recorded" 0 2 "$passed" "${sha_a} ${sha_b}"
run "a repeated commit is recorded once" 0 1 "$passed" "${sha_a} ${sha_a}"
run "a failure before any commit exists records nothing and exits 0" 0 0 "$broken" ""
run "a pass with no commit is an error" 1 0 "$passed" ""
run "a malformed commit is refused" 1 0 "$passed" "not-a-sha"
export REQUIRED="p"
run "a required job that succeeded records success" 0 1 "$passed" "$sha_a" "state=${ok}"
run "a required job that was skipped records failure" 0 1 "{\"p\":{\"result\":\"skipped\"},\"q\":{\"result\":\"${ok}\"}}" "$sha_a" "state=${bad}"
run "a required job missing from needs records failure" 0 1 "{\"q\":{\"result\":\"${ok}\"}}" "$sha_a" "state=${bad}"
run "a required job that failed records failure" 0 1 "{\"p\":{\"result\":\"${bad}\"}}" "$sha_a" "state=${bad}"
REQUIRED="p q"
run "every required job must pass" 0 1 "$passed" "$sha_a" "state=${bad}"
unset REQUIRED
run "the context is sent" 0 1 "$passed" "$sha_a" "context=release/dry-run"

: > "${scratch}/log"
PATH="${scratch}/bin:${PATH}" GH_LOG="${scratch}/log" GH_REPO=o/r COMMITS="$sha_a" CONTEXT=c RUN_URL=u bash "$script" >/dev/null 2>&1
got=$?
if [ "$got" -eq 64 ]; then echo "ok   missing NEEDS is a usage error"; else echo "FAIL missing NEEDS exits ${got}, want 64"; fail=1; fi

exit "$fail"
