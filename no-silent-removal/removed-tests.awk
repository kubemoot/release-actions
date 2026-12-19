# Reads `git diff -M -U0` and prints one "<sign><TAB><test name>" line for every test name on a
# removed (-) or added (+) line of a test file. The caller keeps the names that only appear removed.
# Test files and names by language:
#   Go    *_test.go          func TestX / FuzzX, t.Run("name", table fields name:/desc:/description:/title:
#   JS/TS *.test.* *.spec.*  it( test( describe( with a string, also with .only/.skip style suffixes
#   Java  *Test.java *IT.java  a method after @Test / @ParameterizedTest / @RepeatedTest
#   Py    test_*.py          def test_x
#   Shell *.test.sh test-*.sh *_test.sh  check "name" / expect "name"; a deleted file with none counts by file name

function lang(f) {
  if (f ~ /_test[.]go$/) return "go"
  if (f ~ /[.](test|spec)[.][jt]sx?$/) return "js"
  if (f ~ /(Test|IT)[.]java$/) return "java"
  if (f ~ /(^|\/)test_[^\/]*[.]py$/) return "py"
  if (f ~ /([.]test[.]sh|_test[.]sh)$/ || f ~ /(^|\/)test-[^\/]*[.]sh$/) return "sh"
  return ""
}

# string_at(s): the string literal that starts at the first character of s, up to the same quote
# character, so an apostrophe inside a double-quoted name does not cut it.
function string_at(s,    q, end) {
  q = substr(s, 1, 1)
  s = substr(s, 2)
  end = index(s, q)
  if (end == 0) return ""
  return substr(s, 1, end - 1)
}

function go_name(line,    s) {
  if (match(line, /func ([(][^)]*[)] )?(Test|Fuzz)[A-Za-z0-9_]*/)) {
    s = substr(line, RSTART, RLENGTH)
    sub(/^func ([(][^)]*[)] )?/, "", s)
    return s
  }
  if (match(line, /t[.]Run\("[^"]+"/)) return substr(line, RSTART + 7, RLENGTH - 8)
  if (match(line, /(name|desc|description|title):[[:space:]]*"[^"]+"/)) {
    s = substr(line, RSTART, RLENGTH)
    sub(/^[a-z]+:[[:space:]]*"/, "", s)
    sub(/"$/, "", s)
    return s
  }
  return ""
}

# it("x"  test.skip("x"  describe.only("x"  and the table forms it.each([...])("x" / test.each`...`("x".
function js_name(line,    q, open) {
  q = "\047"
  open = "(^|[^A-Za-z0-9_.])(it|test|describe)([.][A-Za-z]+)*[(][" q "\"`]"
  if (match(line, open)) return string_at(substr(line, RSTART + RLENGTH - 1))
  if (line ~ /(^|[^A-Za-z0-9_.])(it|test|describe)[.]each/ && match(line, "[)][(][" q "\"`]")) {
    return string_at(substr(line, RSTART + RLENGTH - 1))
  }
  return ""
}

# The annotation can sit on its own line, so java_name keeps the state in the global annot.
function java_name(line,    name) {
  name = ""
  if (line ~ /@(Test|ParameterizedTest|RepeatedTest)([^A-Za-z]|$)/ && line !~ /void /) {
    annot = 1
  } else if (match(line, /void [A-Za-z0-9_]+[(]/)) {
    if (annot || line ~ /@(Test|ParameterizedTest|RepeatedTest)/) name = substr(line, RSTART + 5, RLENGTH - 6)
    annot = 0
  }
  return name
}

function py_name(line) {
  if (match(line, /def test_[A-Za-z0-9_]+/)) return substr(line, RSTART + 4, RLENGTH - 4)
  return ""
}

function sh_name(line,    s) {
  if (match(line, /(^|[[:space:]])(check|expect)[[:space:]]+"[^"]+"/)) {
    s = substr(line, RSTART, RLENGTH)
    sub(/^[^"]*"/, "", s)
    sub(/"$/, "", s)
    return s
  }
  return ""
}

function name_of(line, lg) {
  if (lg == "go") return go_name(line)
  if (lg == "js") return js_name(line)
  if (lg == "java") return java_name(line)
  if (lg == "py") return py_name(line)
  if (lg == "sh") return sh_name(line)
  return ""
}

# A deleted shell test file that holds no named case is removed by its file name.
function flush() {
  if (deleted && lg == "sh" && !named) {
    base = cur
    sub(/^.*\//, "", base)
    print "-\t" base
  }
  deleted = 0
  named = 0
}

# path_of(line): the path of a "--- a/x" or "+++ b/x" line, without the prefix, or "" for /dev/null.
# git appends a tab to the path when it holds a space.
function path_of(line,    p) {
  p = substr(line, 5)
  sub(/\t.*$/, "", p)
  if (p == "/dev/null") return ""
  return substr(p, 3)
}

# A comment line that gains a test name does not add the test back.
function is_comment(line) {
  return line ~ /^[[:space:]]*(\/\/|\/\*|\*|#)/
}

/^diff --git / {
  flush()
  cur = $4
  sub(/^b\//, "", cur)
  lg = lang(cur)
  annot = 0
  next
}
/^deleted file mode/ { deleted = 1; next }
/^--- / {
  annot = 0
  p = path_of($0)
  if (p != "") { cur = p; lg = lang(p) }
  next
}
/^[+][+][+] / {
  p = path_of($0)
  if (p != "") { cur = p; if (lg == "") lg = lang(p) }
  next
}
/^@@/ { annot = 0; next }
lg == "" { next }
/^[-+]/ {
  if (substr($0, 1, 1) == "+" && is_comment(substr($0, 2))) next
  name = name_of(substr($0, 2), lg)
  if (name != "") {
    print substr($0, 1, 1) "\t" name
    if (lg == "sh") named = 1
  }
}
END { flush() }
