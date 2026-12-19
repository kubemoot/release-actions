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

function quoted(s,    q) {
  q = "\047"
  sub("^[^" q "\"`]*[" q "\"`]", "", s)
  sub("[" q "\"`]$", "", s)
  return s
}

function go_name(line,    s) {
  if (match(line, /func (Test|Fuzz)[A-Za-z0-9_]*/)) return substr(line, RSTART + 5, RLENGTH - 5)
  if (match(line, /t[.]Run\("[^"]+"/)) return substr(line, RSTART + 7, RLENGTH - 8)
  if (match(line, /(name|desc|description|title):[[:space:]]*"[^"]+"/)) {
    s = substr(line, RSTART, RLENGTH)
    sub(/^[a-z]+:[[:space:]]*"/, "", s)
    sub(/"$/, "", s)
    return s
  }
  return ""
}

function js_name(line,    q) {
  q = "\047"
  if (match(line, "(^|[^A-Za-z0-9_.])(it|test|describe)([.][a-z]+)*[(][" q "\"`][^" q "\"`]+[" q "\"`]")) {
    return quoted(substr(line, RSTART, RLENGTH))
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
  if ($2 != "/dev/null") {
    old = $2
    sub(/^a\//, "", old)
    lg = lang(old)
    if (lg != "") cur = old
  }
  next
}
/^[+][+][+] / { next }
/^@@/ { annot = 0; next }
lg == "" { next }
/^[-+]/ {
  name = name_of(substr($0, 2), lg)
  if (name != "") {
    print substr($0, 1, 1) "\t" name
    if (lg == "sh") named = 1
  }
}
END { flush() }
