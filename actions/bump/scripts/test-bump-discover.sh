#!/bin/bash
#
# Stub tests for bump-discover.sh: a fake `brew` on PATH replays a livecheck
# run whose JSON array is complete but whose exit status is non-zero, the way
# Homebrew reports that one entry's check raised.
#
# Usage: bash test-bump-discover.sh
#
# Backticks in single-quoted strings are Markdown code fences, not
# command substitution.
# shellcheck disable=SC2016

set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject="${script_dir}/bump-discover.sh"

work_root=$(mktemp -d)
trap 'rm -rf "$work_root"' EXIT

fake_bin="${work_root}/bin"
mkdir -p "$fake_bin"
cat >"${fake_bin}/brew" <<'FAKE_BREW'
#!/bin/bash
set -euo pipefail
if [ "${1:-}" = "livecheck" ]; then
  printf '%s' "$FAKE_LIVECHECK_JSON"
  exit "${FAKE_LIVECHECK_EXIT:-0}"
fi
if [ "${1:-}" = "bump" ]; then
  write_dir=""
  for arg in "$@"; do
    case "$arg" in
      --write-pr-to=*) write_dir="${arg#--write-pr-to=}" ;;
    esac
  done
  entry="${*: -1}"
  entry="${entry##*/}"
  printf '{"casks":{"%s":{"version":"1.1"}}}\n' "$entry" >"${write_dir}/${entry}.json"
  exit 0
fi
echo "unexpected brew call: $*" >&2
exit 2
FAKE_BREW
chmod +x "${fake_bin}/brew"

livecheck_json='[
  {"cask":"broken","status":"error","messages":["JSON::ParserError: unexpected token"]},
  {"cask":"candidate","version":{"current":"1.0","latest":"1.1","outdated":true},"meta":{}}
]'

passed=0
failed=0
case_no=0

pass() {
  passed=$((passed + 1))
  printf 'PASS %s\n' "$1"
}

fail() {
  failed=$((failed + 1))
  printf 'FAIL %s: %s\n' "$1" "$2"
}

assert_eq() {
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1" "expected [$2] got [$3]"
  fi
}

assert_contains() {
  if [[ "$2" == *"$3"* ]]; then
    pass "$1"
  else
    fail "$1" "missing [$3] in [$2]"
  fi
}

begin_case() {
  case_no=$((case_no + 1))
  case_name="$1"
  case_dir="${work_root}/$(printf '%02d' "$case_no")-${case_name}"
  out_dir="${case_dir}/out"
  mkdir -p "$out_dir"
  livecheck_exit=0
}

run_subject() {
  PATH="${fake_bin}:${PATH}" \
    FAKE_LIVECHECK_JSON="$livecheck_json" \
    FAKE_LIVECHECK_EXIT="$livecheck_exit" \
    LEG=linux \
    TAP=brewforge/fixture \
    CASK_NAMES="brewforge/fixture/broken brewforge/fixture/candidate" \
    OUT_DIR="$out_dir" \
    bash "$subject" >"${case_dir}/stdout" 2>"${case_dir}/stderr"
}

expect_run() {
  run_status=0
  run_subject || run_status=$?
}

status_lines() {
  wc -l <"${out_dir}/status-linux.jsonl" | tr -d ' '
}

status_field() {
  jq -r --arg entry "$1" --arg field "$2" \
    'select(.entry == $entry) | .[$field]' "${out_dir}/status-linux.jsonl"
}

# --- non-zero livecheck exit with a complete JSON array ---------------------

begin_case nonzero-with-json
livecheck_exit=1
expect_run
assert_eq "nonzero-with-json: leg exits 0" "0" "$run_status"
assert_eq "nonzero-with-json: every entry has one status line" "2" "$(status_lines)"
assert_eq "nonzero-with-json: error entry class" "error" "$(status_field broken class)"
assert_eq "nonzero-with-json: error entry detail" \
  "JSON::ParserError: unexpected token" "$(status_field broken detail)"
assert_eq "nonzero-with-json: candidate class" \
  "proposal" "$(status_field candidate class)"
assert_eq "nonzero-with-json: candidate proposal lands in bumps" \
  "1.1" "$(jq -r '.candidate.casks.candidate.version' "${out_dir}/bumps-linux.json")"

# --- non-zero livecheck exit without a parseable array ---------------------

begin_case nonzero-empty-output
livecheck_json=""
livecheck_exit=1
expect_run
if [ "$run_status" -ne 0 ]; then
  pass "nonzero-empty-output: leg fails"
else
  fail "nonzero-empty-output: leg fails" "exit 0"
fi
assert_contains "nonzero-empty-output: stderr names the livecheck failure" \
  "$(cat "${case_dir}/stderr")" "livecheck"

begin_case nonzero-garbage
livecheck_json="not json"
livecheck_exit=1
expect_run
if [ "$run_status" -ne 0 ]; then
  pass "nonzero-garbage: leg fails"
else
  fail "nonzero-garbage: leg fails" "exit 0"
fi

# --- zero livecheck exit keeps its existing path ----------------------------

begin_case zero-with-json
livecheck_json='[
  {"cask":"broken","status":"error","messages":["JSON::ParserError: unexpected token"]},
  {"cask":"candidate","version":{"current":"1.0","latest":"1.1","outdated":true},"meta":{}}
]'
livecheck_exit=0
expect_run
assert_eq "zero-with-json: leg exits 0" "0" "$run_status"
assert_eq "zero-with-json: every entry has one status line" "2" "$(status_lines)"
assert_eq "zero-with-json: error entry class" "error" "$(status_field broken class)"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
