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
