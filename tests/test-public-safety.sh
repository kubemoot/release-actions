#!/usr/bin/env bash
# Tests public-safety/public-safety.sh against fixture git repositories and a stub gitleaks.
# Usage: bash tests/test-public-safety.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../public-safety/public-safety.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
fail=0

# The stub logs its subcommand and exits with the code in LEAKS_RC, so a test chooses what
# gitleaks says.
cat > "${scratch}/gitleaks" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "${GITLEAKS_LOG:-/dev/null}"
exit "${LEAKS_RC:-0}"
STUB
chmod +x "${scratch}/gitleaks"

# Built from pieces so that this test file does not hold a match itself.
host="homelab.dij""ure.com"
addr="192.168"".1.20"
key="-----BEGIN RSA PRIV""ATE KEY-----"
token="ghp_""abcdefghijklmnopqrstuvwxyz0123456789"

# repo NAME: a fresh git repository at scratch/NAME with one clean tracked file.
repo() {
  mkdir -p "${scratch}/$1"
  git -C "${scratch}/$1" init -q
  echo "nothing to see" > "${scratch}/$1/readme.md"
  git -C "${scratch}/$1" add -A
}
# put NAME FILE CONTENT: adds a tracked file.
put() {
  printf '%s\n' "$3" > "${scratch}/$1/$2"
  git -C "${scratch}/$1" add "$2"
}

# expect NAME WANT_EXIT REPO [PATTERN_IN_OUTPUT] [NOT_IN_OUTPUT]; env passes through.
expect() {
  local name="$1" want="$2" dir="$3" must="${4:-}" never="${5:-}" got=0
  ROOT="${scratch}/${dir}" GITLEAKS_BIN="${scratch}/gitleaks" bash "$script" >"${scratch}/out" 2>&1 || got=$?
  if [ "$got" -ne "$want" ]; then echo "FAIL ${name} (exit ${got}, want ${want})"; fail=1; return; fi
  if [ -n "$must" ] && ! grep -qF -- "$must" "${scratch}/out"; then echo "FAIL ${name} (output lacks: ${must})"; fail=1; return; fi
  if [ -n "$never" ] && grep -qF -- "$never" "${scratch}/out"; then echo "FAIL ${name} (output holds: ${never})"; fail=1; return; fi
  echo "ok   ${name}"
}

repo clean
expect "a clean repository passes" 0 clean

repo host; put host notes.md "see https://${host}/x"
expect "a host of one install fails and names file, line and pattern" 1 host "notes.md:1:dijure-domain"
expect "a finding never prints the matched text" 1 host "" "${host}"

repo harbor; put harbor values.yaml "image: harbor-homela""b.example/x"
expect "the registry host fails" 1 harbor "values.yaml:1:harbor-host"

repo robot
# shellcheck disable=SC2016
put robot ci.txt 'user: robot$ci-push'
expect "a robot account fails" 1 robot "ci.txt:1:robot-account"

repo tok; put tok a.txt "k=${token}"
expect "a token fails" 1 tok "a.txt:1:github-token"

repo pk; put pk k.txt "${key}"
expect "a private key header fails" 1 pk "k.txt:1:private-key"

repo addr; put addr net.md "node ${addr}"
expect "a private address passes by default" 0 addr
PRIVATE_ADDRESSES=true expect "a private address fails when asked" 1 addr "net.md:1:private-address-192"
PATTERNS="harbor-host" PRIVATE_ADDRESSES=true expect "selected patterns plus addresses" 1 addr "private-address-192"
PATTERNS="harbor-host" expect "only the selected pattern runs" 0 addr
PATTERNS="no-such-pattern" expect "an unknown pattern cannot run" 2 addr "unknown pattern"

printf 'notes.md|dijure-domain|a contact address the project publishes\n' > "${scratch}/host/.public-safety-allow"
expect "an allowlist entry covers that file and pattern" 0 host
put host other.md "again ${host}"
expect "an allowlist entry does not cover another file" 1 host "other.md:1:dijure-domain"
printf 'notes.md|dijure-domain|reason\nother.md|dijure-domain|reason\n' > "${scratch}/host/.public-safety-allow"
expect "one entry per file covers both" 0 host
printf 'notes.md|*|any pattern here, by design\n' > "${scratch}/pk/.public-safety-allow"
expect "an entry for a different file hides nothing" 1 pk "k.txt:1:private-key"
printf 'k.txt|private-key|a redaction fixture\n' > "${scratch}/pk/.public-safety-allow"
expect "an entry for the file and pattern passes" 0 pk
printf 'k.txt|github-token|wrong pattern\n' > "${scratch}/pk/.public-safety-allow"
expect "an entry for another pattern hides nothing" 1 pk "k.txt:1:private-key"
printf 'k.txt|*|every pattern\n' > "${scratch}/pk/.public-safety-allow"
expect "a wildcard entry covers every pattern of that file" 0 pk
printf 'k.txt|private-key|\n' > "${scratch}/pk/.public-safety-allow"
expect "an allowlist line without a reason is an error" 2 pk "needs PATH|PATTERN|REASON"

repo leak
LEAKS_RC=1 expect "a gitleaks finding fails" 1 leak
LEAKS_RC=2 expect "a gitleaks that cannot run is an error" 2 leak
got=0
ROOT="${scratch}/leak" GITLEAKS_BIN="${scratch}/absent" bash "$script" >"${scratch}/out" 2>&1 || got=$?
if [ "$got" -eq 2 ] && grep -q "gitleaks not found" "${scratch}/out"; then echo "ok   a missing gitleaks is an error"; else echo "FAIL a missing gitleaks exits ${got}"; fail=1; fi

# Outside a git repository: every file under ROOT, except the directories skipped at the root.
mkdir -p "${scratch}/plain/node_modules" "${scratch}/plain/docs/node_modules"
echo "see ${host}" > "${scratch}/plain/page.md"
expect "a tree that is not a repository is scanned" 1 plain "page.md:1:dijure-domain"
printf 'page.md|dijure-domain|a published contact\n' > "${scratch}/plain/.public-safety-allow"
expect "the allowlist works outside a repository" 0 plain
echo "node ${host}" > "${scratch}/plain/node_modules/x.md"
expect "node_modules at the root is skipped" 0 plain
echo "node ${host}" > "${scratch}/plain/docs/node_modules/x.md"
expect "a nested node_modules is scanned" 1 plain "docs/node_modules/x.md:1:dijure-domain"

# An untracked file of a repository is not read.
repo untracked
echo "see ${host}" > "${scratch}/untracked/loose.md"
expect "an untracked file in a repository is not scanned" 0 untracked

# gitleaks reads the history of a repository and the directory of a plain tree.
: > "${scratch}/gl.log"
GITLEAKS_LOG="${scratch}/gl.log" expect "gitleaks runs" 0 clean
printf 'dir\n' > "${scratch}/gl.want"
rm -f "${scratch}/plain/.public-safety-allow" "${scratch}/plain/node_modules/x.md" "${scratch}/plain/docs/node_modules/x.md" "${scratch}/plain/page.md"
: > "${scratch}/gl2.log"
GITLEAKS_LOG="${scratch}/gl2.log" expect "gitleaks runs on a plain tree" 0 plain
if [ "$(cat "${scratch}/gl.log")" = git ] && [ "$(cat "${scratch}/gl2.log")" = dir ]; then
  echo "ok   gitleaks scans git history for a repository and the directory for a plain tree"
else
  echo "FAIL gitleaks modes: $(cat "${scratch}/gl.log") / $(cat "${scratch}/gl2.log")"; fail=1
fi

# The root can be the first argument.
got=0
GITLEAKS_BIN="${scratch}/gitleaks" bash "$script" "${scratch}/host" >"${scratch}/out" 2>&1 || got=$?
if [ "$got" -eq 0 ]; then echo "ok   the root is the first argument"; else echo "FAIL the root argument exits ${got}"; fail=1; fi
echo "see ${host}" > "${scratch}/host/more.md"; git -C "${scratch}/host" add more.md
got=0
GITLEAKS_BIN="${scratch}/gitleaks" bash "$script" "${scratch}/host" >"${scratch}/out" 2>&1 || got=$?
if [ "$got" -eq 1 ]; then echo "ok   a finding under the root argument fails"; else echo "FAIL the root argument exits ${got}, want 1"; fail=1; fi

exit "$fail"
