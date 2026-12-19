# Reads `git diff -M -U0` and prints one "<sign><TAB><test name>" line for every test name on a
# removed (-) or added (+) line of a test file. The caller keeps the names that only appear removed.
# A skip added to a test disables it, so it counts as removing that test: the test's name is printed with
# "-" (and with "+" when a skip is taken out). Skips by language: Go t.Skip( / t.Skipf( / t.SkipNow(
# (the test is the enclosing func), JS .skip( .fixme( xit( xtest( xdescribe(, Java @Disabled, Python
# @pytest.mark.skip* and @unittest.skip*.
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
# js_name sets the global jsskip when the call disables the test (.skip, .fixme, xit, xtest, xdescribe).
function js_name(line,    q, open, call) {
  q = "\047"
  jsskip = 0
  open = "(^|[^A-Za-z0-9_.])(x?it|x?test|x?describe)([.][A-Za-z]+)*[(][" q "\"`]"
  if (match(line, open)) {
    call = substr(line, RSTART, RLENGTH)
    jsskip = (call ~ /[.](skip|fixme)/ || call ~ /(^|[^A-Za-z0-9_.])x(it|test|describe)/)
    return string_at(substr(line, RSTART + RLENGTH - 1))
  }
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
# skip_decorator: a Java or Python line that disables the test it decorates.
function skip_decorator(line, lg) {
  if (lg == "java") return line ~ /@Disabled/
  if (lg == "py") return line ~ /@(unittest[.]skip|pytest[.]mark[.]skip)/
  return 0
}

# decorated_name: the test a skip decorator applies to, read from a later line.
function decorated_name(line, lg) {
  if (lg == "java" && match(line, /void [A-Za-z0-9_]+[(]/)) return substr(line, RSTART + 5, RLENGTH - 6)
  if (lg == "py" && match(line, /def test_[A-Za-z0-9_]+/)) return substr(line, RSTART + 4, RLENGTH - 4)
  return ""
}

function resolve_pending(line,    n) {
  n = decorated_name(line, lg)
  if (n != "") {
    print "-\t" n
    pend = 0
  }
}

# A Go func line, from a hunk header or a line of the diff, names the test a t.Skip belongs to.
function track_func(line,    s) {
  if (lg != "go") return
  s = go_name(line)
  if (s ~ /^(Test|Fuzz)/ && line ~ /^func /) cur_func = s
}

/^@@/ {
  annot = 0; pend = 0; hunk_unskip = 0; cur_func = ""
  split("", skipped_name)
  hdr = $0
  sub(/^@@[^@]*@@ ?/, "", hdr)
  track_func(hdr)
  next
}
lg == "" { next }
/^ / {
  track_func(substr($0, 2))
  if (pend) resolve_pending(substr($0, 2))
  next
}
# A skip line removed and added in one hunk is a reindent or an edit of a test that stays skipped.
# note_skip returns 1 when it printed the line's names itself.
function note_skip(sign, line,    n) {
  if (lg == "go" && line ~ /[.]Skip(f|Now)?[(]/) {
    if (sign == "-") hunk_unskip = 1
    else if (!hunk_unskip && cur_func != "") print "-\t" cur_func
    return 1
  }
  if (lg == "js" && jsskip) {
    n = js_name(line)
    if (sign == "-") { skipped_name[n] = 1; print "-\t" n }
    else print (n in skipped_name ? "+" : "-") "\t" n
    return 1
  }
  if (skip_decorator(line, lg)) {
    if (sign == "-") hunk_unskip = 1
    else if (!hunk_unskip) pend = 1
  }
  return 0
}
/^[-+]/ {
  sign = substr($0, 1, 1)
  line = substr($0, 2)
  if (sign == "+" && is_comment(line)) next
  if (lg == "js") js_name(line)
  if (note_skip(sign, line)) next
  if (sign == "+") { track_func(line); if (pend) resolve_pending(line) }
  name = name_of(line, lg)
  if (name != "") {
    print sign "\t" name
    if (lg == "sh") named = 1
  }
}
END { flush() }
