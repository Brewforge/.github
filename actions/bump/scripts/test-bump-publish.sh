#!/bin/bash
#
# Stub tests for bump-publish.sh push behaviour: a fake `brew` writes the
# `branch`/`pr` outputs and a fake `gh` records its argv, against a real bare
# git remote that already holds the bot branch from an earlier run that pushed
# but never opened the pull request.
#
# Usage: bash test-bump-publish.sh

set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
subject="${script_dir}/bump-publish.sh"

work_root=$(mktemp -d)
trap 'rm -rf "$work_root"' EXIT

fake_bin="${work_root}/bin"
mkdir -p "$fake_bin"
cat >"${fake_bin}/brew" <<'FAKE_BREW'
#!/bin/bash
set -euo pipefail
if [ "${1:-}" = "bump" ]; then
  printf 'branch=%s\n' "$FAKE_BRANCH" >>"$GITHUB_OUTPUT"
  printf 'pr={"title":"Bump foo to 1.2","body":"Created by bump"}\n' >>"$GITHUB_OUTPUT"
  exit 0
fi
echo "unexpected brew call: $*" >&2
exit 2
FAKE_BREW
cat >"${fake_bin}/gh" <<'FAKE_GH'
#!/bin/bash
set -euo pipefail
printf '%s\0' "$@" | jq -Rcs 'split("\u0000") | .[:-1]' >>"$FAKE_GH_LOG"
exit 0
FAKE_GH
chmod +x "${fake_bin}/brew" "${fake_bin}/gh"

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
  mkdir -p "${case_dir}/out"
  remote="${case_dir}/remote.git"
  repo="${case_dir}/repo"
  gh_log="${case_dir}/gh.log"
  out_file="${case_dir}/github-output"
  : >"$gh_log"
  : >"$out_file"

  git init --bare -q "$remote"
  git init -q -b main "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'base\n' >"${repo}/cask.rb"
  git -C "$repo" add cask.rb
  git -C "$repo" commit -q -m base
  git -C "$repo" remote add origin "$remote"
  git -C "$repo" push -q origin main

  jq -n '{foo: {version: "1.2", casks: {foo: {version: "1.2"}}}}' >"${case_dir}/bumps.json"
}

create_bot_branch() {
  local content="$1"
  git -C "$repo" checkout -q -b bump-foo-1.2
  printf '%s\n' "$content" >"${repo}/cask.rb"
  git -C "$repo" commit -q -am "bump foo 1.2"
}

push_bot_branch() {
  local content="$1"
  create_bot_branch "$content"
  git -C "$repo" push -q origin bump-foo-1.2
}

recreate_bot_branch() {
  local content="$1"
  git -C "$repo" checkout -q main
  git -C "$repo" branch -q -D bump-foo-1.2
  git -C "$repo" checkout -q -b bump-foo-1.2
  printf '%s\n' "$content" >"${repo}/cask.rb"
  git -C "$repo" commit -q -am "bump foo 1.2"
}

run_subject() {
  (
    cd "$repo" &&
      PATH="${fake_bin}:${PATH}" \
        FAKE_BRANCH="bump-foo-1.2" \
        FAKE_GH_LOG="$gh_log" \
        GH_TOKEN="stub-token" \
        GITHUB_OUTPUT="$out_file" \
        BUMPS_JSON="${case_dir}/bumps.json" \
        bash "$subject" brewforge/fixture/foo cask "${case_dir}/out"
  ) >"${case_dir}/stdout" 2>"${case_dir}/stderr"
}

expect_run() {
  run_status=0
  run_subject || run_status=$?
}

# --- retry after a push that never opened a pull request --------------------

begin_case orphan-branch-retry
push_bot_branch "round one"
recreate_bot_branch "round two"
expect_run
assert_eq "orphan-branch-retry: publish cell exits 0" "0" "$run_status"
assert_eq "orphan-branch-retry: result is a success" "true" \
  "$(jq -r '.ok' "${case_dir}/out/publish/foo.json")"
assert_eq "orphan-branch-retry: the remote branch now carries this run's commit" \
  "$(git -C "$repo" rev-parse bump-foo-1.2)" "$(git -C "$remote" rev-parse bump-foo-1.2)"
assert_eq "orphan-branch-retry: pull request opens for the branch" "bump-foo-1.2" \
  "$(sed -n 1p "$gh_log" | jq -r '. as $args | $args[([range(0; $args | length) | select($args[.] == "--head")][0]) + 1]')"

# --- a push that genuinely fails stays a publish failure --------------------

begin_case push-failure
create_bot_branch "round one"
git -C "$repo" remote set-url origin "${case_dir}/missing.git"
expect_run
assert_eq "push-failure: publish cell exits 0" "0" "$run_status"
assert_eq "push-failure: result is a failure" "false" \
  "$(jq -r '.ok' "${case_dir}/out/publish/foo.json")"
assert_contains "push-failure: reason names the push step" \
  "$(jq -r '.reason' "${case_dir}/out/publish/foo.json")" "publish push: "

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
