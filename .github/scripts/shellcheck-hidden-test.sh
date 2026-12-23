#!/bin/bash
# Tests shellcheck-hidden.sh: a finding hidden behind a directive, wherever
# ShellCheck accepts one, must show in its list. CI runs this in the
# ShellCheck job with the ShellCheck it pins, as $SHELLCHECK, and Ubuntu's
# bash 5.2; elsewhere set $PARSE_WITH to a bash 5.2 or later.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# lists <script body>: the list for a repository whose only script is
# scripts/a.sh, with a bash shebang and then the body. Uses $case_dir so
# cases run in parallel without sharing paths.
lists() {
  local repo=$case_dir/repo
  rm -rf "$repo"
  mkdir -p "$repo/scripts"
  printf '#!/bin/bash\n%s\n' "$1" >"$repo/scripts/a.sh"
  (cd "$repo" && "$here/shellcheck-hidden.sh")
}

# lint <script body>: what ShellCheck reports for a script with a bash
# shebang and then the body. ShellCheck exits 1 when it reports anything,
# so its exit code and its report are read apart.
lint() {
  local report rc=0
  printf '#!/bin/bash\n%s\n' "$1" >"$case_dir/lint.sh"
  report=$("${SHELLCHECK:-shellcheck}" --shell=bash --norc -f gcc "$case_dir/lint.sh") || rc=$?
  if [ "$rc" -gt 1 ]; then
    echo "shellcheck failed (exit code $rc)"
  else
    printf '%s\n' "$report"
  fi
}

# run_hides <name> <script body>: the directive in the body hides the SC2086 on
# "echo $x", which ShellCheck reports once the directive names another
# check instead, and the list holds it. A directive ShellCheck can't parse
# where it stands hides nothing: the lint fails on it.
run_hides() {
  local list control
  list=$(lists "$2")
  control=${2//disable=SC2086/disable=SC1000}
  control=${control//disable=all/disable=SC1000}
  if grep -q 'SC2086' <<<"$(lint "$2")" || ! grep -q 'SC2086' <<<"$(lint "$control")"; then
    echo "FAIL $1: the directive hides nothing"
    return 1
  elif grep -qxF $'scripts/a.sh\tSC2086\techo $x' <<<"$list"; then
    echo "ok   $1"
  else
    echo "FAIL $1: the list is: ${list:-empty}"
    return 1
  fi
}

# run_refuses <name> <script body>: the copy without directives would not parse
# as the script does, so shellcheck-hidden.sh must fail.
run_refuses() {
  if lists "$2" >/dev/null 2>&1; then
    echo "FAIL $1: gave a list"
    return 1
  else
    echo "ok   $1 fails"
  fi
}

CASE_FN=()
CASE_ARG1=()
CASE_ARG2=()

hides() {
  CASE_FN+=("run_hides")
  CASE_ARG1+=("$1")
  CASE_ARG2+=("$2")
}

refuses() {
  CASE_FN+=("run_refuses")
  CASE_ARG1+=("$1")
  CASE_ARG2+=("$2")
}

add_case() {
  CASE_FN+=("$1")
  CASE_ARG1+=("${2:-}")
  CASE_ARG2+=("${3:-}")
}

hides directive $'x=$1\n# shellcheck disable=SC2086\necho $x  '
hides "directive for all checks" $'x=$1\n# shellcheck disable=all\necho $x'
hides "directive for the file" $'# shellcheck disable=SC2086\nx=$1\necho $x'
hides "braces after a directive" $'x=$1\n# shellcheck disable=SC2086\n{\ntrue\necho $x\n}'
hides "a function after a directive" $'x=$1\n# shellcheck disable=SC2086\nf() {\n  echo $x\n}\nf'
hides "no space after #" $'x=$1\n#shellcheck disable=SC2086\necho $x'
hides "tabs" $'x=$1\n#\tshellcheck\tdisable=SC2086\necho $x'
hides "spaces before #" $'x=$1\n  # shellcheck disable=SC2086\necho $x'
hides "a directive after ;" $'x=$1\ntrue;# shellcheck disable=SC2086\necho $x'
hides "a directive after (" $'x=$1\n(# shellcheck disable=SC2086\necho $x\n)'
hides "a directive after &" $'x=$1\ntrue &# shellcheck disable=SC2086\necho $x'
hides "a directive inside \$(" $'x=$1\ny=$(# shellcheck disable=SC2086\necho $x\n)\necho "$y"'
hides "a directive after a case pattern" $'x=$1\ncase $2 in\na)# shellcheck disable=SC2086\necho $x\n;;\nesac'
hides "a directive after a # in a string" $'x=$1\ntrue " #";# shellcheck disable=SC2086\necho $x'
hides "a here-document that ends at a line with a #" \
  $'x=$1\n# shellcheck disable=SC2086\n{\n: <<\'#~E\'\n#E\n: <<\'true\'\n#~E\necho $x\ntrue\n}'

refuses "a directive inside backticks" $'x=$1\ny=`# shellcheck disable=SC2086\necho $x\n`\necho "$y"'
refuses "a # shellcheck in a string" $'echo "# shellcheck disable=SC2086"'
refuses "a # shellcheck in a here-document" $'cat <<EOF\n# shellcheck disable=SC2086\nEOF'
refuses "a here-document a changed line would end early" \
  $'x=$1\n# shellcheck disable=SC2086\n{\n: <<\'#~ shellcheck E\'\n# shellcheck E\n: <<\'true\'\n#~ shellcheck E\necho $x\ntrue\n}'
refuses "a script bash cannot parse" $'if true; then\necho'

# bash reads $BASH_ENV before --pretty-print; one that exits there would
# print nothing for the script and the copy alike. This one exits only
# while bash reads scripts/a.sh, not while it runs shellcheck-hidden.sh.
case_bash_env() {
  printf '%s\n' "case \$0 in *scripts/a.sh) exit 0 ;; esac" >"$case_dir/bash-env"
  if (BASH_ENV="$case_dir/bash-env" lists $'echo "# shellcheck disable=SC2086"') >/dev/null 2>&1; then
    echo "FAIL a \$BASH_ENV that exits gave a list"
    return 1
  else
    echo "ok   a \$BASH_ENV that exits fails"
  fi
}

case_line_comment() {
  local list
  list=$(lists $'x=$1\n# shellcheck disable=SC2086\necho $x # a note')
  if grep -qxF $'scripts/a.sh\tSC2086\techo $x # a note' <<<"$list"; then
    echo "ok   a line's comment as it is"
  else
    echo "FAIL a line's comment as it is, but the list is: ${list:-empty}"
    return 1
  fi
}

case_second_hidden_copy() {
  local list
  list=$(lists $'x=$1\n# shellcheck disable=SC2086\n{\necho $x\necho $x\n}')
  if [ "$(grep -cxF $'scripts/a.sh\tSC2086\techo $x' <<<"$list")" = 2 ]; then
    echo "ok   a second hidden copy of a line"
  else
    echo "FAIL a second hidden copy of a line, but the list is: ${list:-empty}"
    return 1
  fi
}

make_rc_fixture() {
  mkdir -p "$case_dir/rc/scripts" "$case_dir/home"
  printf 'disable=SC2086\n' >"$case_dir/rc/.shellcheckrc"
  cp "$case_dir/rc/.shellcheckrc" "$case_dir/rc/scripts/.shellcheckrc"
  cp "$case_dir/rc/.shellcheckrc" "$case_dir/home/.shellcheckrc"
  printf '%s' $'#!/bin/bash\nx=$1\necho $x\n' >"$case_dir/rc/scripts/a.sh"
}

# A .shellcheckrc in the repository, in the home folder or SHELLCHECK_OPTS
# can hide a finding too.
case_shellcheckrc() {
  local setting=$1 list
  make_rc_fixture
  if [ "$setting" = HOME ]; then
    setting="HOME=$case_dir/home"
  fi
  list=$(cd "$case_dir/rc" && env "$setting" "$here/shellcheck-hidden.sh") || true
  if grep -q 'SC2086' <<<"$list"; then
    echo "ok   .shellcheckrc with $setting"
  else
    echo "FAIL .shellcheckrc with $setting hides a finding from the list"
    return 1
  fi
}

case_missing_shellcheck() {
  make_rc_fixture
  if (cd "$case_dir/rc" && SHELLCHECK="$case_dir/no-such-shellcheck" "$here/shellcheck-hidden.sh") >/dev/null 2>&1; then
    echo "FAIL a missing shellcheck gave a list"
    return 1
  else
    echo "ok   a missing shellcheck fails"
  fi
}

# A shellcheck that fails may still write a report.
case_failing_shellcheck() {
  make_rc_fixture
  cat >"$case_dir/failing-shellcheck" <<'EOF'
#!/bin/bash
echo '{"comments": []}'
exit 2
EOF
  chmod +x "$case_dir/failing-shellcheck"
  if (cd "$case_dir/rc" && SHELLCHECK="$case_dir/failing-shellcheck" "$here/shellcheck-hidden.sh") >/dev/null 2>&1; then
    echo "FAIL a shellcheck that exits 2 gave a list"
    return 1
  else
    echo "ok   a shellcheck that exits 2 fails"
  fi
}

# A bash without --pretty-print could print nothing for the script and the
# copy alike.
case_old_bash() {
  mkdir -p "$case_dir/repo/scripts"
  printf '%s' $'#!/bin/bash\nx=$1\n# shellcheck disable=SC2086\necho $x\n' >"$case_dir/repo/scripts/a.sh"
  printf '#!/bin/bash\necho "GNU bash, version 5.1.16(1)-release"\n' >"$case_dir/old-bash"
  chmod +x "$case_dir/old-bash"
  if (cd "$case_dir/repo" && PARSE_WITH="$case_dir/old-bash" "$here/shellcheck-hidden.sh") >/dev/null 2>&1; then
    echo "FAIL bash 5.1 gave a list"
    return 1
  else
    echo "ok   bash 5.1 fails"
  fi
}

case_nothing_hidden() {
  local list
  list=$(lists $'# shellcheck disable=SC2086 # nothing to hide\nx=$1\necho "$x"')
  if [ -z "$list" ]; then
    echo "ok   nothing hidden"
  else
    echo "FAIL nothing hidden, but the list is: $list"
    return 1
  fi
}

add_case case_bash_env
add_case case_line_comment
add_case case_second_hidden_copy
add_case case_shellcheckrc HOME
add_case case_shellcheckrc SHELLCHECK_OPTS=--exclude=SC2086
add_case case_missing_shellcheck
add_case case_failing_shellcheck
add_case case_old_bash
add_case case_nothing_hidden

JOBS=${SHELLCHECK_HIDDEN_TEST_JOBS:-}
if [ -z "$JOBS" ]; then
  JOBS=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
fi
case $JOBS in
  '' | *[!0-9]* | 0) JOBS=4 ;;
esac
if [ "$JOBS" -gt 8 ]; then
  JOBS=8
fi
if [ "$JOBS" -gt "${#CASE_FN[@]}" ]; then
  JOBS=${#CASE_FN[@]}
fi

mkdir "$tmp/claim" "$tmp/out" "$tmp/status"

run_one_case() {
  local case_dir=$1 fn=$2 arg1=$3 arg2=$4
  case $fn in
    run_hides) run_hides "$arg1" "$arg2" ;;
    run_refuses) run_refuses "$arg1" "$arg2" ;;
    case_bash_env) case_bash_env ;;
    case_line_comment) case_line_comment ;;
    case_second_hidden_copy) case_second_hidden_copy ;;
    case_shellcheckrc) case_shellcheckrc "$arg1" ;;
    case_missing_shellcheck) case_missing_shellcheck ;;
    case_failing_shellcheck) case_failing_shellcheck ;;
    case_old_bash) case_old_bash ;;
    case_nothing_hidden) case_nothing_hidden ;;
    *)
      echo "FAIL unknown case: $fn"
      return 1
      ;;
  esac
}

run_worker() {
  local idx case_dir rc
  for idx in "${!CASE_FN[@]}"; do
    [ -d "$tmp/claim/$idx" ] && continue
    mkdir "$tmp/claim/$idx" 2>/dev/null || continue
    case_dir=$(mktemp -d "$tmp/case.XXXXXX")
    set +e
    (
      set -euo pipefail
      run_one_case "$case_dir" "${CASE_FN[$idx]}" "${CASE_ARG1[$idx]}" "${CASE_ARG2[$idx]}"
    ) >"$tmp/out/$idx" 2>&1
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      echo ok >"$tmp/status/$idx"
    else
      echo fail >"$tmp/status/$idx"
    fi
  done
}

worker_pids=()
for ((w = 0; w < JOBS; w++)); do
  run_worker &
  worker_pids+=("$!")
done
failed=0
if [ ${#worker_pids[@]} -gt 0 ]; then
  for pid in "${worker_pids[@]}"; do
    wait "$pid" || failed=1
  done
fi

for idx in "${!CASE_FN[@]}"; do
  if [ -f "$tmp/out/$idx" ]; then
    cat "$tmp/out/$idx"
  fi
  if [ ! -f "$tmp/status/$idx" ] || [ "$(<"$tmp/status/$idx")" != ok ]; then
    failed=1
  fi
done

exit "$failed"
