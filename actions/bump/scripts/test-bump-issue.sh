#!/bin/bash
#
# Stub tests for bump-issue.sh: a fake `gh` on PATH records every invocation as
# one JSON array of arguments and replays the fixture issue list, so each
# branch of the issue state machine is asserted through the gh call sequence
# and arguments it produces.
#
# Usage: bash test-bump-issue.sh

# Backticks in single-quoted strings are Markdown code fences, not
# command substitution.
# shellcheck disable=SC2016

set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject="${script_dir}/bump-issue.sh"

work_root=$(mktemp -d)
trap 'rm -rf "$work_root"' EXIT

fake_bin="${work_root}/bin"
mkdir -p "$fake_bin"
cat >"${fake_bin}/gh" <<'FAKE_GH'
#!/bin/bash
set -euo pipefail
printf '%s\0' "$@" | jq -Rcs 'split("\u0000") | .[:-1]' >>"$FAKE_GH_LOG"
if [ "${1:-}" = "issue" ] && [ "${2:-}" = "list" ]; then
  cat "$FAKE_GH_ISSUES"
fi
exit 0
FAKE_GH
chmod +x "${fake_bin}/gh"

label="bump失败"
assignee="Oscaner"
run_url="https://github.com/brewforge/homebrew-chinese/actions/runs/12345"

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

assert_not_contains() {
  if [[ "$2" != *"$3"* ]]; then
    pass "$1"
  else
    fail "$1" "unexpected [$3] in [$2]"
  fi
}

begin_case() {
  case_no=$((case_no + 1))
  case_name="$1"
  case_dir="${work_root}/$(printf '%02d' "$case_no")-${case_name}"
  mkdir -p "${case_dir}/publish"
  log="${case_dir}/gh.log"
  issues="${case_dir}/issues.json"
  issues_jsonl="${case_dir}/issues.jsonl"
  status="${case_dir}/discovery-status.json"
  publish_dir="${case_dir}/publish"
  : >"$log"
  : >"$issues_jsonl"
}

add_issue() {
  jq -cn --argjson number "$1" --arg title "$2" --arg state "$3" --arg body "$4" \
    '{number: $number, title: $title, state: $state, body: $body}' >>"$issues_jsonl"
}

finish_issues() {
  jq -s '.' "$issues_jsonl" >"$issues"
}

run_subject() {
  PATH="${fake_bin}:${PATH}" \
    FAKE_GH_LOG="$log" \
    FAKE_GH_ISSUES="$issues" \
    LABEL="$label" \
    ASSIGNEE="$assignee" \
    RUN_URL="$run_url" \
    bash "$subject" "$status" "$publish_dir"
}

expect_failure() {
  run_failure_status=0
  run_subject >"${case_dir}/stdout" 2>"${case_dir}/stderr" || run_failure_status=$?
}

expect_run() {
  run_status=0
  run_subject >"${case_dir}/stdout" 2>"${case_dir}/stderr" || run_status=$?
}

run_output() {
  cat "${case_dir}/stdout" "${case_dir}/stderr"
}

call_seq() {
  jq -r '
    [ .[0], .[1],
      (if .[2] != null and (.[2] | test("^-") | not) then .[2] else empty end)
    ] | join(" ")
  ' "$log"
}

call_count() {
  wc -l <"$log" | tr -d ' '
}

call_arg() {
  sed -n "${1}p" "$log" | jq -r --arg flag "$2" '
    . as $args
    | ([range(0; $args | length) | select($args[.] == $flag)]) as $positions
    | if ($positions | length) > 0 then $args[$positions[0] + 1] else "" end
  '
}

# --- creation and exact title matching --------------------------------------

begin_case create
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: clone failed"}], nonfailures: []}' >"$status"
finish_issues
run_subject
assert_eq "create: call sequence" "$(printf 'issue list\nissue create')" "$(call_seq)"
assert_eq "create: list uses --state all" "all" "$(call_arg 1 --state)"
assert_eq "create: list uses the label" "$label" "$(call_arg 1 --label)"
assert_eq "create: title" "bump 失败：alpha" "$(call_arg 2 --title)"
assert_eq "create: label" "$label" "$(call_arg 2 --label)"
assert_eq "create: assignee" "$assignee" "$(call_arg 2 --assignee)"
body=$(call_arg 2 --body)
assert_contains "create: body run log link" "$body" "$run_url"
assert_contains "create: body auto-close condition" "$body" "自动关闭条件"
assert_contains "create: body reason code block" "$body" "$(printf '```\nError: clone failed\n```')"

begin_case exact-title-create
jq -n '{proposals: [], failures: [{entry: "easytier", reason: "Error: network"}], nonfailures: []}' >"$status"
add_issue 11 "bump 失败：easytier-cli" OPEN "$(printf 'intro\n\n```\nError: network\n```\n')"
finish_issues
run_subject
assert_eq "exact-title: creates for easytier despite easytier-cli issue" "$(printf 'issue list\nissue create')" "$(call_seq)"
assert_eq "exact-title: created title" "bump 失败：easytier" "$(call_arg 2 --title)"

begin_case exact-title-open
jq -n '{proposals: [], failures: [{entry: "easytier", reason: "Error: network"}], nonfailures: []}' >"$status"
add_issue 11 "bump 失败：easytier-cli" OPEN "$(printf 'intro\n\n```\nError: other\n```\n')"
add_issue 12 "bump 失败：easytier" OPEN "$(printf 'intro\n\n```\nError: network\n```\n')"
finish_issues
run_subject
assert_eq "exact-title: touches only the easytier issue" "$(printf 'issue list\nissue edit 12')" "$(call_seq)"

# --- failure path on existing issues ----------------------------------------

same_body=$(printf 'intro\n\n```\nError: same\ndetail line\n```\n')
begin_case same-class
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: same"}], nonfailures: []}' >"$status"
add_issue 3 "bump 失败：alpha" OPEN "$same_body"
finish_issues
run_subject
assert_eq "same-class: edit only, no comment" "$(printf 'issue list\nissue edit 3')" "$(call_seq)"
assert_eq "same-class: body unchanged" "$same_body" "$(call_arg 2 --body)"

changed_body=$(printf 'intro\n\n```\nError: old\ndetail line\n```\n\nfooter\n')
begin_case changed-class
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: new"}], nonfailures: []}' >"$status"
add_issue 3 "bump 失败：alpha" OPEN "$changed_body"
finish_issues
run_subject
assert_eq "changed-class: comment then edit" "$(printf 'issue list\nissue comment 3\nissue edit 3')" "$(call_seq)"
comment=$(call_arg 2 --body)
assert_contains "changed-class: comment names old class" "$comment" "Error: old"
assert_contains "changed-class: comment names new class" "$comment" "Error: new"
assert_contains "changed-class: comment carries run link" "$comment" "$run_url"
assert_eq "changed-class: block first line rewritten, rest kept" \
  "$(printf 'intro\n\n```\nError: new\ndetail line\n```\n\nfooter\n')" "$(call_arg 3 --body)"

begin_case empty-reason
jq -n '{proposals: [], failures: [{entry: "alpha", reason: ""}], nonfailures: []}' >"$status"
finish_issues
run_subject
assert_eq "empty-reason: creates the issue" "$(printf 'issue list\nissue create')" "$(call_seq)"
body=$(call_arg 2 --body)
assert_contains "empty-reason: declared fallback class" "$body" "$(printf '```\nfailure: no output\n```')"
assert_not_contains "empty-reason: no null class" "$body" "null"

begin_case empty-reason-existing
jq -n '{proposals: [], failures: [{entry: "alpha", reason: ""}], nonfailures: []}' >"$status"
add_issue 3 "bump 失败：alpha" OPEN "$(printf 'intro\n\n```\nError: old\n```\n')"
finish_issues
run_subject
assert_eq "empty-reason-existing: comment then edit" "$(printf 'issue list\nissue comment 3\nissue edit 3')" "$(call_seq)"
assert_contains "empty-reason-existing: comment records the fallback" "$(call_arg 2 --body)" "failure: no output"
assert_eq "empty-reason-existing: block rewritten to the fallback" \
  "$(printf 'intro\n\n```\nfailure: no output\n```\n')" "$(call_arg 3 --body)"

begin_case reason-block-after-heading
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: new"}], nonfailures: []}' >"$status"
add_issue 5 "bump 失败：alpha" OPEN \
  "$(printf '手工说明\n\n```\nbrew install demo\n```\n\n## 失败原因\n\n```\nError: old\ndetail line\n```\n')"
finish_issues
run_subject
assert_eq "reason-block: comment then edit" "$(printf 'issue list\nissue comment 5\nissue edit 5')" "$(call_seq)"
comment=$(call_arg 2 --body)
assert_contains "reason-block: old class read from the reason block" "$comment" "失败原因变化：Error: old → Error: new"
assert_not_contains "reason-block: snippet text never used as class" "$comment" "brew install demo"
assert_eq "reason-block: reason block rewritten, earlier snippet untouched" \
  "$(printf '手工说明\n\n```\nbrew install demo\n```\n\n## 失败原因\n\n```\nError: new\ndetail line\n```\n')" \
  "$(call_arg 3 --body)"

begin_case reason-block-missing-after-heading
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: fresh"}], nonfailures: []}' >"$status"
add_issue 6 "bump 失败：alpha" OPEN \
  "$(printf '手工说明\n\n```\nbrew install demo\n```\n\n## 失败原因\n')"
finish_issues
run_subject
assert_eq "heading-no-block: comment then edit" "$(printf 'issue list\nissue comment 6\nissue edit 6')" "$(call_seq)"
assert_eq "heading-no-block: block appended after the body" \
  "$(printf '手工说明\n\n```\nbrew install demo\n```\n\n## 失败原因\n\n```\nError: fresh\n```\n')" \
  "$(call_arg 3 --body)"

begin_case empty-reason-heading-later-fence
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: new"}], nonfailures: []}' >"$status"
add_issue 7 "bump 失败：alpha" OPEN \
  "$(printf '## 失败原因\n\n（未填写）\n\n## 其它\n\n```\nbrew install demo\n```\n')"
finish_issues
run_subject
assert_eq "later-fence: comment then edit" "$(printf 'issue list\nissue comment 7\nissue edit 7')" "$(call_seq)"
comment=$(call_arg 2 --body)
assert_contains "later-fence: new class recorded as the class" "$comment" "失败原因：Error: new"
assert_not_contains "later-fence: later-section snippet never used as class" "$comment" "brew install demo"
assert_eq "later-fence: reason block added inside the reason section, later snippet untouched" \
  "$(printf '## 失败原因\n\n```\nError: new\n```\n\n（未填写）\n\n## 其它\n\n```\nbrew install demo\n```\n')" \
  "$(call_arg 3 --body)"
rewritten_later_fence=$(call_arg 3 --body)

begin_case later-fence-stable
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: new"}], nonfailures: []}' >"$status"
add_issue 7 "bump 失败：alpha" OPEN "$rewritten_later_fence"
finish_issues
run_subject
assert_eq "later-fence: rewritten body keeps the class on the next run" \
  "$(printf 'issue list\nissue edit 7')" "$(call_seq)"

begin_case no-block
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: fresh"}], nonfailures: []}' >"$status"
add_issue 4 "bump 失败：alpha" OPEN "手工写过的正文"
finish_issues
run_subject
assert_eq "no-block: comment then edit" "$(printf 'issue list\nissue comment 4\nissue edit 4')" "$(call_seq)"
comment=$(call_arg 2 --body)
assert_contains "no-block: comment records the new class" "$comment" "Error: fresh"
assert_eq "no-block: block appended, body kept" \
  "$(printf '手工写过的正文\n\n```\nError: fresh\n```\n')" "$(call_arg 3 --body)"

begin_case closed-reopen
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: new"}], nonfailures: []}' >"$status"
add_issue 4 "bump 失败：alpha" CLOSED "$(printf 'intro\n\n```\nError: older\n```\n')"
add_issue 9 "bump 失败：alpha" CLOSED "$(printf 'intro\n\n```\nError: old\n```\n')"
finish_issues
run_subject
assert_eq "reopen: highest closed, reopen then comment then edit" \
  "$(printf 'issue list\nissue reopen 9\nissue comment 9\nissue edit 9')" "$(call_seq)"
assert_eq "reopen: block rewritten" \
  "$(printf 'intro\n\n```\nError: new\n```\n')" "$(call_arg 4 --body)"

begin_case closed-same-class
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: same"}], nonfailures: []}' >"$status"
add_issue 9 "bump 失败：alpha" CLOSED "$(printf 'intro\n\n```\nError: same\n```\n')"
finish_issues
run_subject
assert_eq "reopen same class: reopen then edit, no comment" \
  "$(printf 'issue list\nissue reopen 9\nissue edit 9')" "$(call_seq)"

begin_case open-over-closed
jq -n '{proposals: [], failures: [{entry: "alpha", reason: "Error: same"}], nonfailures: []}' >"$status"
add_issue 2 "bump 失败：alpha" OPEN "$(printf 'intro\n\n```\nError: same\n```\n')"
add_issue 9 "bump 失败：alpha" CLOSED "$(printf 'intro\n\n```\nError: other\n```\n')"
finish_issues
run_subject
assert_eq "open-over-closed: operates the open issue" "$(printf 'issue list\nissue edit 2')" "$(call_seq)"

begin_case publish-failure
jq -n '{proposals: ["gamma"], failures: [], nonfailures: []}' >"$status"
jq -n '{entry: "gamma", ok: false, reason: "publish push: fatal: could not read from remote"}' \
  >"${publish_dir}/gamma.json"
add_issue 8 "bump 失败：gamma" OPEN "$(printf 'intro\n\n```\nError: old\n```\n')"
finish_issues
run_subject
assert_eq "publish-failure: comment then edit" "$(printf 'issue list\nissue comment 8\nissue edit 8')" "$(call_seq)"
assert_eq "publish-failure: reason becomes the class" \
  "$(printf 'intro\n\n```\npublish push: fatal: could not read from remote\n```\n')" "$(call_arg 3 --body)"

# --- non-failure close texts ------------------------------------------------

close_case() {
  local name="$1" status_json="$2" entry="$3" expected="$4"
  begin_case "$name"
  printf '%s\n' "$status_json" >"$status"
  add_issue 5 "bump 失败：${entry}" OPEN "existing body"
  finish_issues
  run_subject
  assert_eq "$name: list then close" "$(printf 'issue list\nissue close 5')" "$(call_seq)"
  assert_eq "$name: close comment" "$expected" "$(call_arg 2 --comment)"
  assert_eq "$name: close reason" "completed" "$(call_arg 2 --reason)"
}

close_minor() {
  jq -n --arg entry alpha --arg class "$1" --arg detail "$2" \
    '{proposals: [], failures: [], nonfailures: [{entry: $entry, class: $class, detail: $detail}]}'
}

close_case close-uptodate "$(close_minor uptodate 1.0)" alpha "已是最新（livecheck 无更新）"
close_case close-skipped "$(close_minor skipped "blocked by upstream")" alpha "skipped: blocked by upstream"
close_case close-skipped-empty "$(close_minor skipped "")" alpha "skipped"
close_case close-disabled "$(close_minor disabled "")" alpha "disabled"
close_case close-deprecated "$(close_minor deprecated "")" alpha "deprecated"
close_case close-latest "$(close_minor latest "")" alpha "version :latest"
close_case close-unversioned "$(close_minor unversioned "")" alpha "unversioned"
close_case close-versioned "$(close_minor versioned "")" alpha "versioned"
close_case close-cooldown "$(close_minor cooldown "")" alpha "cooldown / 已有 bump PR，未开新单"
close_case close-throttle "$(close_minor throttle "should only be updated every 30 days")" alpha \
  "throttle: should only be updated every 30 days"

begin_case close-publish-ok
jq -n '{proposals: ["gamma"], failures: [], nonfailures: []}' >"$status"
jq -n '{entry: "gamma", ok: true, version: "2.0.0"}' >"${publish_dir}/gamma.json"
add_issue 6 "bump 失败：gamma" OPEN "existing body"
finish_issues
run_subject
assert_eq "close-publish-ok: list then close" "$(printf 'issue list\nissue close 6')" "$(call_seq)"
assert_eq "close-publish-ok: close comment" "已升级到 2.0.0" "$(call_arg 2 --comment)"

begin_case close-already-open-pr
jq -n '{proposals: ["gamma"], failures: [], nonfailures: []}' >"$status"
jq -n '{entry: "gamma", ok: true, class: "already-open-pr"}' >"${publish_dir}/gamma.json"
add_issue 7 "bump 失败：gamma" OPEN "existing body"
finish_issues
run_subject
assert_eq "close-already-open-pr: list then close" "$(printf 'issue list\nissue close 7')" "$(call_seq)"
assert_eq "close-already-open-pr: close comment" "已有 open 的 bump PR" "$(call_arg 2 --comment)"

begin_case close-no-open
jq -n '{proposals: [], failures: [], nonfailures: [{entry: "alpha", class: "uptodate", detail: ""}]}' >"$status"
add_issue 5 "bump 失败：alpha" CLOSED "existing body"
finish_issues
run_subject
assert_eq "close-no-open: nothing closed" "$(printf 'issue list')" "$(call_seq)"

# --- one run carrying all three input sets ----------------------------------

begin_case mixed
jq -n '{
  proposals: ["gamma"],
  failures: [{entry: "alpha", reason: "Error: alpha broke"}],
  nonfailures: [{entry: "beta", class: "uptodate", detail: "1.0"}]
}' >"$status"
jq -n '{entry: "gamma", ok: true, version: "3.1.0"}' >"${publish_dir}/gamma.json"
add_issue 1 "bump 失败：alpha" OPEN "$(printf 'intro\n\n```\nError: previous\n```\n')"
add_issue 2 "bump 失败：beta" OPEN "existing body"
add_issue 30 "bump 失败：gamma" OPEN "existing body"
add_issue 40 "bump 失败：delta" OPEN "existing body"
finish_issues
run_subject
assert_eq "mixed: every entry handled once in plan order" \
  "$(printf 'issue list\nissue close 30\nissue list\nissue comment 1\nissue edit 1\nissue list\nissue close 2')" \
  "$(call_seq)"
assert_eq "mixed: gamma closed with the new version" "已升级到 3.1.0" "$(call_arg 2 --comment)"
assert_eq "mixed: alpha reason rewritten" \
  "$(printf 'intro\n\n```\nError: alpha broke\n```\n')" "$(call_arg 5 --body)"
assert_eq "mixed: beta closed as uptodate" "已是最新（livecheck 无更新）" "$(call_arg 7 --comment)"

# --- rejected inputs --------------------------------------------------------

begin_case unknown-class
jq -n '{proposals: [], failures: [], nonfailures: [{entry: "alpha", class: "weird", detail: ""}]}' >"$status"
add_issue 5 "bump 失败：alpha" OPEN "existing body"
finish_issues
expect_failure
if [ "$run_failure_status" -ne 0 ]; then pass "unknown-class: exits non-zero"; else fail "unknown-class: exits non-zero" "exit 0"; fi
assert_eq "unknown-class: no gh calls" "0" "$(call_count)"

begin_case missing-publish
jq -n '{
  proposals: ["gamma"],
  failures: [{entry: "alpha", reason: "Error: alpha broke"}],
  nonfailures: [{entry: "beta", class: "uptodate", detail: "1.0"}]
}' >"$status"
add_issue 1 "bump 失败：alpha" CLOSED "$(printf 'intro\n\n```\nError: previous\n```\n')"
add_issue 2 "bump 失败：beta" OPEN "existing body"
add_issue 30 "bump 失败：gamma" OPEN "existing body"
finish_issues
expect_run
if [ "$run_status" -eq 0 ]; then pass "missing-publish: exits 0"; else fail "missing-publish: exits 0" "exit ${run_status}"; fi
assert_contains "missing-publish: notice names the skipped entry" "$(run_output)" \
  "notice: gamma publish result missing — skipped"
assert_eq "missing-publish: other entries still handled" \
  "$(printf 'issue list\nissue reopen 1\nissue comment 1\nissue edit 1\nissue list\nissue close 2')" "$(call_seq)"
assert_eq "missing-publish: no gh call touches the skipped entry" "0" \
  "$(jq -s '[ .[] | select(index("bump 失败：gamma")) ] | length' "$log")"

begin_case duplicate-entry
jq -n '{
  proposals: [],
  failures: [{entry: "alpha", reason: "Error: broke"}],
  nonfailures: [{entry: "alpha", class: "uptodate", detail: ""}]
}' >"$status"
finish_issues
expect_failure
if [ "$run_failure_status" -ne 0 ]; then pass "duplicate-entry: exits non-zero"; else fail "duplicate-entry: exits non-zero" "exit 0"; fi
assert_eq "duplicate-entry: no gh calls" "0" "$(call_count)"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
