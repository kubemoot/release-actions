#!/usr/bin/env bash
# Tests check-shipped-urls/check-shipped-urls.sh against two local stub servers (python3 -m
# http.server on localhost), one for the live site and one for the docs preview, both stopped
# by the trap. Nothing reaches the network.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../check-shipped-urls/check-shipped-urls.sh"
scratch="$(mktemp -d)"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -rf "${scratch}"' EXIT
fail=0
live_url=""
preview_url=""
good=https://kubemoot.org/docs/good/
only_preview=https://kubemoot.org/docs/pending/

# serve NAME PAGE...: serves a directory holding each PAGE (a path with an index.html) on a
# free localhost port and sets <NAME>_url once the server reports its port.
serve() {
  local name="$1" page port=""
  shift
  mkdir -p "${scratch}/${name}"
  for page in "$@"; do
    mkdir -p "${scratch}/${name}/${page}"
    echo ok > "${scratch}/${name}/${page}/index.html"
  done
  (cd "${scratch}/${name}" && exec python3 -u -m http.server 0 --bind 127.0.0.1 > "${scratch}/${name}.log" 2>&1) &
  pids+=("$!")
  # Wait by state: the server prints its port when it listens (50 x 0.1 s is only the safety net).
  for _ in {1..50}; do
    port="$(sed -n 's/.* port \([0-9][0-9]*\).*/\1/p' "${scratch}/${name}.log")"
    [ -n "$port" ] && break
    sleep 0.1
  done
  [ -n "$port" ] || { echo "FAIL stub server ${name} did not start"; exit 1; }
  printf -v "${name}_url" '%s' "http://127.0.0.1:${port}"
}

serve live docs/good
serve preview docs/good docs/pending

# repo NAME CONTENT: a git repository with one README holding CONTENT.
repo() {
  mkdir -p "${scratch}/$1"
  printf '%s\n' "$2" > "${scratch}/$1/README.md"
  git -C "${scratch}/$1" init -q
  git -C "${scratch}/$1" add README.md
  echo "${scratch}/$1"
}

# expect NAME WANT_EXIT PATTERN ROOT [ENV...]: runs the script; checks the status and that the
# output matches PATTERN.
expect() {
  local name="$1" want="$2" pattern="$3" dir="$4" got out
  shift 4
  out="$(env ROOT="$dir" LIVE_BASE="$live_url" PREVIEW_BASE="$preview_url" "$@" bash "$script" 2>&1)"
  got=$?
  if [ "$got" -eq "$want" ] && grep -q -- "$pattern" <<<"$out"; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name} (exit ${got} want ${want}, pattern ${pattern})"
    printf '  %s\n' "${out//$'\n'/$'\n  '}"
    fail=1
  fi
}

expect "a good link passes" 0 "1 URL(s) checked, 0 failed" "$(repo good "See ${good}")"
expect "a known-bad link fails" 1 "docs/gone/ answers on neither" "$(repo bad "See https://kubemoot.org/docs/gone/")"
expect "a page only the preview serves passes with a note" 0 "notice::${only_preview}" "$(repo pending "Read ${only_preview}")"
expect "punctuation and Markdown parens are not part of the URL" 0 "1 URL(s) checked, 0 failed" \
  "$(repo punct "[x](${good}). Also ${good}, and ${good}!")"
expect "a look-alike host is not a kubemoot.org URL" 0 "0 URL(s) checked" "$(repo alike "https://kubemoot.org.example/docs/gone/")"
expect "a fragment is not part of the page" 0 "0 failed" "$(repo frag "${good}#section")"
expect "a repository without URLs passes" 0 "0 URL(s) checked" "$(repo none "nothing here")"

notes="${scratch}/notes"
mkdir -p "$notes"
echo "Install: https://kubemoot.org/docs/gone/" > "${notes}/notes.md"
expect "a bad URL in the release notes fails" 1 "docs/gone/" "$(repo clean "nothing")" EXTRA_PATHS="$notes"
echo "Install: ${only_preview}" > "${notes}/notes.md"
expect "a preview-only URL in the release notes passes" 0 "notice::" "$(repo clean2 "nothing")" EXTRA_PATHS="$notes"
expect "a preview that is down does not rescue a bad URL" 1 "answers on neither" "$(repo down "${only_preview}")" PREVIEW_BASE=http://127.0.0.1:9
expect "no preview configured does not rescue a bad URL" 1 "answers on neither" "$(repo nopreview "${only_preview}")" PREVIEW_BASE=
expect "a missing ROOT is a usage error" 64 "is not a directory" "${scratch}/nowhere"

exit "$fail"
