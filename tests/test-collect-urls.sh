#!/usr/bin/env bash
# Tests check-shipped-urls/collect-urls.sh on fixture repositories (no network): URLs come out of
# tracked files and extra paths without trailing punctuation, look-alike hosts are ignored, and
# an empty result, a missing extra path, a non-git root and a git without PCRE grep each fail.
# (The docs repository's scripts/test-lib.sh holds the stub-server helpers of its own tests; this
# repository's tests need no server, so nothing is shared across the two repositories.)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../check-shipped-urls/collect-urls.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
fail=0

# repo NAME CONTENT: a git repository whose README holds CONTENT.
repo() {
  mkdir -p "${scratch}/$1"
  printf '%s\n' "$2" > "${scratch}/$1/README.md"
  git -C "${scratch}/$1" init -q
  git -C "${scratch}/$1" add README.md
  echo "${scratch}/$1"
}

# expect NAME WANT_EXIT PATTERN ROOT [ENV...]: the status, and the output (standard output and
# error) matching PATTERN.
expect() {
  local name="$1" want="$2" pattern="$3" dir="$4" got out
  shift 4
  out="$(env ROOT="$dir" "$@" bash "$script" 2>&1)"
  got=$?
  if [ "$got" -eq "$want" ] && grep -q -- "$pattern" <<<"$out"; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name} (exit ${got} want ${want}, pattern ${pattern})"
    printf '  %s\n' "${out//$'\n'/$'\n  '}"
    fail=1
  fi
}

expect "a URL in a tracked file is collected" 0 "^https://kubemoot.org/docs/a/$" "$(repo one 'See https://kubemoot.org/docs/a/')"
expect "punctuation and Markdown parens are not part of the URL" 0 "^https://kubemoot.org/docs/a/$" \
  "$(repo punct '[x](https://kubemoot.org/docs/a/). Also https://kubemoot.org/docs/a/, and https://kubemoot.org/docs/a/!')"
expect "a fragment stays on the URL" 0 "^https://kubemoot.org/docs/a/#top$" "$(repo frag 'https://kubemoot.org/docs/a/#top')"
expect "a look-alike host is not collected" 1 "found 0 kubemoot.org URL" "$(repo alike 'https://kubemoot.org.example/docs/a/')"
expect "an empty result fails" 1 "expected at least 1" "$(repo none 'nothing here')"
expect "MIN_URLS=0 lets an empty result pass" 0 "0 URL(s)" "$(repo none0 'nothing here')" MIN_URLS=0
expect "MIN_URLS above the count fails" 1 "expected at least 3" "$(repo few 'https://kubemoot.org/docs/a/')" MIN_URLS=3

notes="${scratch}/notes"
mkdir -p "$notes"
echo "Install: https://kubemoot.org/docs/notes-only/" > "${notes}/notes.md"
expect "a URL in an extra path is collected" 0 "notes-only/$" "$(repo clean 'nothing')" EXTRA_PATHS="$notes"
expect "a missing extra path fails" 2 "does not exist" "$(repo clean2 'https://kubemoot.org/docs/a/')" EXTRA_PATHS="${scratch}/nowhere"
mkdir -p "${scratch}/plain"
expect "a root that is not a git checkout fails" 2 "not a git checkout" "${scratch}/plain"
expect "a missing ROOT is a usage error" 64 "is not a directory" "${scratch}/nowhere"
out="${scratch}/urls.txt"
expect "OUTPUT receives the URLs" 0 "1 URL(s)" "$(repo outfile 'https://kubemoot.org/docs/a/')" OUTPUT="$out"
if grep -qx "https://kubemoot.org/docs/a/" "$out"; then echo "ok   the output file holds the URL"; else echo "FAIL the output file holds the URL"; fail=1; fi

# files NAME PATH=CONTENT...: a git repository holding the given files (a path may sit in a directory).
files() {
  local name="$1" spec path
  shift
  mkdir -p "${scratch}/${name}"
  git -C "${scratch}/${name}" init -q
  for spec in "$@"; do
    path="${spec%%=*}"
    mkdir -p "$(dirname "${scratch}/${name}/${path}")"
    printf '%s\n' "${spec#*=}" > "${scratch}/${name}/${path}"
    git -C "${scratch}/${name}" add "$path"
  done
  echo "${scratch}/${name}"
}
# absent NAME ROOT URL: the run succeeds and its output has no line URL.
absent() {
  local name="$1" out
  out="$(env ROOT="$2" MIN_URLS=0 bash "$script" 2>/dev/null)"
  if grep -qxF -- "$3" <<<"$out"; then echo "FAIL ${name}"; printf '  %s\n' "$out"; fail=1; else echo "ok   ${name}"; fi
}

# Identifiers and test files are not links; a real link beside them still is.
real='See https://kubemoot.org/docs/real/'
# shellcheck disable=SC2016 # fixture text holds a literal $id
ids="$(files ids "README.md=${real}" \
  'p.go=const ProfileURI = "https://kubemoot.org/a2a/turn/v1"' \
  'q.go=	profilePrefix = "https://kubemoot.org/a2a/turn/"' \
  'r.go=var idNamespace = uuid.NewSHA1(uuid.NameSpaceURL, []byte("https://kubemoot.org/ompi/crew-memory"))' \
  's.json={"$id": "https://kubemoot.org/schemas/map-v1.json", "$schema": "https://kubemoot.org/schemas/meta.json"}' \
  't.go=ext := []Extension{{URI: "https://kubemoot.org/a2a/turn/v2"}}')"
expect "a real link beside identifiers is collected" 0 "^https://kubemoot.org/docs/real/$" "$ids"
for u in a2a/turn/v1 a2a/turn/ ompi/crew-memory schemas/map-v1.json schemas/meta.json a2a/turn/v2; do
  absent "the identifier /${u} is not collected" "$ids" "https://kubemoot.org/${u}"
done
tests_repo="$(files tst "README.md=${real}" \
  'x_test.go=want := "https://kubemoot.org/x"' 'web/a.test.ts=link("https://kubemoot.org/a")' \
  'scripts/b.test.sh=expect 0 https://kubemoot.org/docs/x/' 'test/c.txt=https://kubemoot.org/nope/' \
  'tests/d.txt=https://kubemoot.org/nope2/' 'testdata/e.txt=https://kubemoot.org/nope3/' 'pkg/test-f.sh=https://kubemoot.org/nope4/' 'a.spec.js=https://kubemoot.org/nope5/')"
for u in x a docs/x/ nope/ nope2/ nope3/ nope4/ nope5/; do
  absent "a test file's /${u} is not collected" "$tests_repo" "https://kubemoot.org/${u}"
done
expect "prose that contains the word Namespace still counts" 0 "^https://kubemoot.org/docs/ns/$" \
  "$(files prose 'README.md=Namespace: see https://kubemoot.org/docs/ns/' 'Prefix.md=URI: [guide](https://kubemoot.org/docs/ns/)')"
expect "a printed URL assigned to a url or link name counts" 0 "^https://kubemoot.org/get-kmctl$" \
  "$(files url 'main.go=const installURL = "https://kubemoot.org/get-kmctl"')"
expect "a URL in a test directory of an extra path is skipped, one beside it is collected" 0 "^https://kubemoot.org/docs/extra/$" \
  "$(repo xrepo 'nothing')" EXTRA_PATHS="$(mkdir -p "${scratch}/ex/test" && echo 'https://kubemoot.org/skip/' >"${scratch}/ex/test/a.txt" && echo 'https://kubemoot.org/docs/extra/' >"${scratch}/ex/b.txt" && echo "${scratch}/ex")"
absent "an extra path's test file URL is not collected" "$(repo xrepo2 'nothing')" "https://kubemoot.org/skip/"

# A git whose grep has no PCRE: a stub that fails `git grep -P` and runs the real git otherwise.
mkdir -p "${scratch}/bin"
real_git="$(command -v git)"
cat > "${scratch}/bin/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *" grep "*" -P "*) exit 128 ;; esac
exec "${real_git}" "\$@"
STUB
chmod +x "${scratch}/bin/git"
expect "a git without PCRE grep fails up front" 2 "PCRE" "$(repo nopcre 'https://kubemoot.org/docs/a/')" PATH="${scratch}/bin:${PATH}"

exit "$fail"
