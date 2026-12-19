#!/usr/bin/env bash
# Tests no-silent-removal/no-silent-removal.sh against throwaway git repositories.
# Usage: bash tests/test-no-silent-removal.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../no-silent-removal/no-silent-removal.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
fail=0

# The commit messages the cases use. "tidy" never names a test.
plain="refactor: tidy"
bang="feat(api)!: drop the old behavior"
nl=$'\n'

# repo NAME: a fresh git repository at scratch/NAME.
repo() {
  mkdir -p "${scratch}/$1"
  git -C "${scratch}/$1" init -q
  git -C "${scratch}/$1" config user.name tester
  git -C "${scratch}/$1" config user.email tester@example.org
  git -C "${scratch}/$1" config commit.gpgsign false
}
# put NAME FILE CONTENT: writes a file (parents included).
put() {
  mkdir -p "$(dirname "${scratch}/$1/$2")"
  printf '%s\n' "$3" > "${scratch}/$1/$2"
}
# commit NAME SUBJECT [BODY]: commits everything in the repository.
commit() {
  git -C "${scratch}/$1" add -A
  if [ -n "${3:-}" ]; then
    git -C "${scratch}/$1" commit -q -m "$2" -m "$3"
  else
    git -C "${scratch}/$1" commit -q -m "$2"
  fi
}
# snap NAME: tags the current commit as the base of the pull request.
snap() { git -C "${scratch}/$1" tag -f base >/dev/null; }

# expect NAME WANT_EXIT REPO [PATTERN_IN_OUTPUT]; BASE is the base tag unless set in the environment.
expect() {
  local name="$1" want="$2" dir="$3" must="${4:-}" got=0 base
  base="${BASE-$(git -C "${scratch}/${dir}" rev-parse base 2>/dev/null || true)}"
  BASE="${base}" ROOT="${scratch}/${dir}" bash "$script" >"${scratch}/out" 2>&1 || got=$?
  if [ "$got" -ne "$want" ]; then echo "FAIL ${name} (exit ${got}, want ${want})"; sed 's/^/     /' "${scratch}/out"; fail=1; return; fi
  if [ -n "$must" ] && ! grep -qF -- "$must" "${scratch}/out"; then echo "FAIL ${name} (output lacks: ${must})"; sed 's/^/     /' "${scratch}/out"; fail=1; return; fi
  echo "ok   ${name}"
}

# removal LABEL FILE OLD NEW TESTNAME: OLD is committed as FILE, then NEW replaces it, and the
# cases cover no marker, each marker and a commit that names the test.
removal() {
  local label="$1" file="$2" old="$3" new="$4" tname="$5" r
  r="rm-${label// /-}"
  build_removal "$r" "$file" "$old" "$new" "$plain"
  expect "${label}: a removed test fails without a marker and is named" 1 "$r" "'${tname}'"
  build_removal "${r}-bang" "$file" "$old" "$new" "$bang"
  expect "${label}: feat!: allows it" 0 "${r}-bang"
  build_removal "${r}-bc" "$file" "$old" "$new" "$plain" "BREAKING CHANGE: the case is gone"
  expect "${label}: BREAKING CHANGE allows it" 0 "${r}-bc"
  build_removal "${r}-rm" "$file" "$old" "$new" "$plain" "Removes: the case is gone"
  expect "${label}: Removes: allows it" 0 "${r}-rm"
  build_removal "${r}-named" "$file" "$old" "$new" "refactor: drop ${tname} for good"
  expect "${label}: a commit naming the test allows it" 0 "${r}-named"
}
# build_removal REPO FILE OLD NEW SUBJECT [BODY]
build_removal() {
  repo "$1"
  put "$1" "$2" "$3"
  commit "$1" "test: add" && snap "$1"
  put "$1" "$2" "$4"
  commit "$1" "$5" "${6:-}"
}

removal "go func" calc_test.go \
  "package x${nl}func TestAlpha(t *testing.T) {}${nl}func TestBeta(t *testing.T) {}" \
  "package x${nl}func TestAlpha(t *testing.T) {}" TestBeta
removal "go t.Run" calc_test.go \
  "package x${nl}func TestAlpha(t *testing.T) {${nl}t.Run(\"beta case\", func(t *testing.T) {})${nl}}" \
  "package x${nl}func TestAlpha(t *testing.T) {${nl}}" "beta case"
removal "go table row" calc_test.go \
  "package x${nl}var rows = []row{{name: \"beta row\"}, {name: \"alpha row\"}}" \
  "package x${nl}var rows = []row{{name: \"alpha row\"}}" "beta row"
removal "typescript it" calc.test.ts \
  "describe('calc', () => {${nl}  it('adds beta', () => {});${nl}  it('adds alpha', () => {});${nl}});" \
  "describe('calc', () => {${nl}  it('adds alpha', () => {});${nl}});" "adds beta"
removal "javascript test.skip" calc.spec.js \
  "test.skip(\"beta skipped\", () => {});${nl}test(\"alpha\", () => {});" \
  "test(\"alpha\", () => {});" "beta skipped"
removal "java Test" CalcTest.java \
  "class CalcTest {${nl}  @Test${nl}  void betaWorks() {}${nl}  @Test${nl}  void alphaWorks() {}${nl}}" \
  "class CalcTest {${nl}  @Test${nl}  void alphaWorks() {}${nl}}" betaWorks
removal "java parameterized IT" CalcIT.java \
  "class CalcIT {${nl}  @ParameterizedTest void betaRuns() {}${nl}  @Test void alphaRuns() {}${nl}}" \
  "class CalcIT {${nl}  @Test void alphaRuns() {}${nl}}" betaRuns
removal "python" test_calc.py \
  "def test_alpha():${nl}    pass${nl}def test_beta():${nl}    pass" \
  "def test_alpha():${nl}    pass" test_beta
removal "shell check" test-calc.sh \
  "check \"alpha case\" 0${nl}check \"beta case\" 0" \
  "check \"alpha case\" 0" "beta case"

# A removed test that comes back only as a comment is still removed.
commented() {
  local label="$1" file="$2" old="$3" new="$4" tname="$5" r
  r="cm-${label// /-}"
  build_removal "$r" "$file" "$old" "$new" "$plain"
  expect "${label}: commenting the test out fails" 1 "$r" "'${tname}'"
}
commented "go" calc_test.go "package x${nl}func TestBeta(t *testing.T) {}" "package x${nl}// func TestBeta(t *testing.T) {}" TestBeta
commented "typescript" calc.test.ts "it('adds beta', () => {});" "// it('adds beta', () => {});" "adds beta"
commented "javascript block comment" calc.spec.js "test('adds beta', () => {});" "/* test('adds beta', () => {}); */" "adds beta"
commented "java" CalcTest.java "class CalcTest {${nl}  @Test${nl}  void betaWorks() {}${nl}}" "class CalcTest {${nl}  // @Test${nl}  // void betaWorks() {}${nl}}" betaWorks
commented "python" test_calc.py "def test_beta():${nl}    pass" "# def test_beta():${nl}#    pass" test_beta
commented "shell" test-calc.sh 'check "beta case" 0' '# check "beta case" 0' "beta case"

# Forms of names the guard reads.
removal "go suite method" calc_test.go \
  "package x${nl}func (s *Suite) TestBeta() {}${nl}func (s *Suite) TestAlpha() {}" \
  "package x${nl}func (s *Suite) TestAlpha() {}" TestBeta
removal "typescript it.each" calc.test.ts \
  "it.each([1, 2])('each beta %s', (n) => {});${nl}it('alpha', () => {});" \
  "it('alpha', () => {});" "each beta %s"
removal "typescript apostrophe" calc.test.ts \
  "it(\"doesn't work\", () => {});${nl}it('alpha', () => {});" \
  "it('alpha', () => {});" "doesn't work"
removal "typescript metacharacters" calc.test.ts \
  "it('works [a+b]', () => {});${nl}it('works a', () => {});" \
  "it('works a', () => {});" "works [a+b]"
removal "path with a space" "my dir/calc_test.go" \
  "package x${nl}func TestBeta(t *testing.T) {}" "package x" TestBeta

# A merge commit in the range: the removal on the merged branch is still read.
repo merged
put merged a_test.go "package x${nl}func TestBeta(t *testing.T) {}"
commit merged "test: add" && snap merged
git -C "${scratch}/merged" checkout -q -b side
put merged a_test.go "package x"
commit merged "$plain"
git -C "${scratch}/merged" checkout -q -
put merged other.txt "other"
commit merged "docs: other"
git -C "${scratch}/merged" -c user.name=tester -c user.email=tester@example.org merge -q --no-ff side -m "Merge branch side"
expect "a removal behind a merge commit fails" 1 merged "'TestBeta'"
git -C "${scratch}/merged" -c user.name=tester -c user.email=tester@example.org commit -q --amend -m "Merge branch side" -m "Removes: TestBeta"
expect "a removal behind a merge commit passes with Removes:" 0 merged

# A missing inventory without a command names no command.
INVENTORY=missing.txt INVENTORY_COMMAND="" expect "a missing inventory with no command fails plainly" 1 merged "is missing or empty"

# Disabling a test in place removes it as far as the guard is concerned.
filler="$(printf '\tx := %s\n' 1 2 3 4 5 6 7 8)"
removal "go t.Skip" calc_test.go \
  "package x${nl}func TestBeta(t *testing.T) {${nl}${filler}${nl}}" \
  "package x${nl}func TestBeta(t *testing.T) {${nl}${filler}${nl}	t.Skip(\"later\")${nl}}" TestBeta
removal "go t.Skipf near the func line" calc_test.go \
  "package x${nl}func TestBeta(t *testing.T) {${nl}	x := 1${nl}}" \
  "package x${nl}func TestBeta(t *testing.T) {${nl}	t.Skipf(\"no %d\", 1)${nl}	x := 1${nl}}" TestBeta
removal "typescript test.skip" calc.test.ts \
  "test('adds beta', () => {});" "test.skip('adds beta', () => {});" "adds beta"
removal "typescript it.fixme" calc.test.ts \
  "it('adds beta', () => {});" "it.fixme('adds beta', () => {});" "adds beta"
removal "typescript xit" calc.test.ts \
  "it('adds beta', () => {});" "xit('adds beta', () => {});" "adds beta"
removal "typescript xdescribe" calc.spec.ts \
  "describe('suite beta', () => {});" "xdescribe('suite beta', () => {});" "suite beta"
removal "typescript describe.skip" calc.spec.ts \
  "describe('suite beta', () => {});" "describe.skip('suite beta', () => {});" "suite beta"
removal "java @Disabled" CalcTest.java \
  "class CalcTest {${nl}  @Test${nl}  void betaWorks() {}${nl}}" \
  "class CalcTest {${nl}  @Disabled(\"later\")${nl}  @Test${nl}  void betaWorks() {}${nl}}" betaWorks
removal "python pytest.mark.skip" test_calc.py \
  "def test_beta():${nl}    pass" "@pytest.mark.skip(reason='later')${nl}def test_beta():${nl}    pass" test_beta
removal "python unittest.skip" test_calc.py \
  "class T:${nl}    def test_beta(self):${nl}        pass" \
  "class T:${nl}    @unittest.skip('later')${nl}    def test_beta(self):${nl}        pass" test_beta

# A test that stays skipped, edited or moved on its line, is not newly disabled; un-skipping passes.
repo reskip
put reskip calc.test.ts "test.skip('adds beta', () => {});${nl}it('other', () => {});"
put reskip calc_test.go "package x${nl}func TestBeta(t *testing.T) {${nl}	t.Skip(\"a\")${nl}}"
commit reskip "test: add" && snap reskip
put reskip calc.test.ts "  test.skip('adds beta', () => {});${nl}it('other', () => {});"
put reskip calc_test.go "package x${nl}func TestBeta(t *testing.T) {${nl}	t.Skip(\"b\")${nl}}"
commit reskip "$plain"
expect "editing a skip that stays passes" 0 reskip
repo unskip
put unskip calc.test.ts "test.skip('adds beta', () => {});"
commit unskip "test: add" && snap unskip
put unskip calc.test.ts "test('adds beta', () => {});"
commit unskip "$plain"
expect "un-skipping a test passes" 0 unskip

# A moved test keeps its name: nothing is removed.
repo moved
put moved a_test.go "package x${nl}func TestAlpha(t *testing.T) {}${nl}func TestBeta(t *testing.T) {}"
commit moved "test: add" && snap moved
put moved a_test.go "package x${nl}func TestAlpha(t *testing.T) {}"
put moved b_test.go "package x${nl}func TestBeta(t *testing.T) {}"
commit moved "$plain"
expect "a test moved to another file passes" 0 moved

# A renamed test file keeps the names it holds.
repo renamed
put renamed old_test.go "package x${nl}func TestAlpha(t *testing.T) {}${nl}func TestBeta(t *testing.T) {}"
commit renamed "test: add" && snap renamed
git -C "${scratch}/renamed" mv old_test.go new_test.go
commit renamed "$plain"
expect "a renamed test file passes" 0 renamed

# A deleted test file removes each of its names.
repo deleted
put deleted a_test.go "package x${nl}func TestAlpha(t *testing.T) {}${nl}func TestBeta(t *testing.T) {}"
commit deleted "test: add" && snap deleted
git -C "${scratch}/deleted" rm -q a_test.go
commit deleted "$plain"
expect "a deleted test file fails and names a test" 1 deleted "'TestAlpha'"
expect "a deleted test file names every test" 1 deleted "'TestBeta'"
git -C "${scratch}/deleted" commit -q --amend -m "feat!: remove the file"
expect "a deleted test file passes with feat!" 0 deleted

# A deleted shell test file without cases counts by its file name.
repo deleted-sh
put deleted-sh test-empty.sh "echo nothing named"
commit deleted-sh "test: add" && snap deleted-sh
git -C "${scratch}/deleted-sh" rm -q test-empty.sh
commit deleted-sh "$plain"
expect "a deleted shell test file without cases fails by file name" 1 deleted-sh "'test-empty.sh'"
git -C "${scratch}/deleted-sh" commit -q --amend -m "refactor: test-empty.sh is replaced"
expect "naming the deleted shell test file allows it" 0 deleted-sh

# A test added, a non-test function removed, and an unrelated change are all fine.
repo benign
put benign main.go "package x${nl}func Beta() {}"
put benign a_test.go "package x${nl}func TestAlpha(t *testing.T) {}"
commit benign "test: add" && snap benign
put benign main.go "package x"
put benign a_test.go "package x${nl}func TestAlpha(t *testing.T) {}${nl}func TestGamma(t *testing.T) {}"
commit benign "$plain"
expect "removing a non-test function and adding a test passes" 0 benign

# Not a pull request: no BASE.
BASE="" expect "no BASE passes with a note" 0 benign "not a pull request"
BASE="0000000000000000000000000000000000000000" expect "an unknown BASE is an error" 2 benign "not a commit"

# --- the surface part ---
inv_cmd="sort src.txt"
# inv_repo NAME: base commit holds src.txt and inventory.txt with items a and b.
inv_repo() {
  repo "$1"
  put "$1" src.txt "b${nl}a"
  put "$1" inventory.txt "a${nl}b"
  commit "$1" "feat: add" && snap "$1"
}
inv_repo inv-ok
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "an unchanged inventory passes" 0 inv-ok
put inv-ok src.txt "b${nl}a${nl}c"
put inv-ok inventory.txt "a${nl}b${nl}c"
commit inv-ok "feat: add c"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "an added item with the inventory updated passes" 0 inv-ok

inv_repo inv-drift
put inv-drift src.txt "b${nl}a${nl}c"
commit inv-drift "feat: add c"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "a surface change without the inventory fails" 1 inv-drift "In the code only: c"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "the drift message gives the regenerate command" 1 inv-drift "sort src.txt > inventory.txt"

inv_repo inv-file
put inv-file inventory.txt "a${nl}b${nl}z"
commit inv-file "feat: add z to the file"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "an item only in the inventory fails" 1 inv-file "In the file only: z"

inv_gone() {
  inv_repo "$1"
  put "$1" src.txt "a"
  put "$1" inventory.txt "a"
  commit "$1" "$2" "${3:-}"
}
inv_gone inv-gone "$plain"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "a removed item without a marker fails" 1 inv-gone "surface item 'b'"
inv_gone inv-gone-bang "feat!: drop b"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "a removed item passes with feat!" 0 inv-gone-bang
inv_gone inv-gone-rm "$plain" "Removes: b"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "a removed item passes with Removes:" 0 inv-gone-rm
inv_gone inv-gone-bc "$plain" "BREAKING CHANGE: b is gone"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "a removed item passes with BREAKING CHANGE" 0 inv-gone-bc
inv_gone inv-gone-named "refactor: drop b"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "naming an item is not enough for the surface" 1 inv-gone-named "surface item 'b'"

repo inv-new
put inv-new readme.md "start"
commit inv-new "docs: start" && snap inv-new
put inv-new src.txt "b${nl}a"
put inv-new inventory.txt "a${nl}b"
commit inv-new "feat: add a surface"
INVENTORY=inventory.txt INVENTORY_COMMAND="${inv_cmd}" expect "an inventory introduced by the pull request passes" 0 inv-new

INVENTORY=inventory.txt INVENTORY_COMMAND="exit 3" expect "a failing inventory command is an error" 2 inv-ok "inventory command failed"
INVENTORY=missing.txt INVENTORY_COMMAND="${inv_cmd}" expect "a missing inventory file fails" 1 inv-ok "missing or empty"
INVENTORY=/etc/hosts INVENTORY_COMMAND="${inv_cmd}" expect "an absolute inventory path is an error" 2 inv-ok "relative to ROOT"

exit "$fail"
