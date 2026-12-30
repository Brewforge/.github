#!/bin/bash
#
# Shared body of the daily bump scripts.
#
# `bump-casks.sh` and `bump-formulae.sh` are thin entry points that only name the
# kind of tap entry they handle. Everything else -- livecheck retries, failure
# tracking through issues, the step summary, the exit code -- lives here, so the
# two kinds cannot drift apart.
#
# Sourced, not executed: the caller owns `set -euo pipefail` and the environment
# (`GITHUB_REPOSITORY`, `GITHUB_RUN_ID`, `GH_TOKEN`, `brew` on PATH).

BUMP_REPO="${BUMP_REPOSITORY:-${GITHUB_REPOSITORY:?set GITHUB_REPOSITORY or BUMP_REPOSITORY}}"
# homebrew-<name> is tapped as <owner>/<name>; the owner is lowercased because
# the tap name is, while GITHUB_REPOSITORY keeps the organisation's own casing.
BUMP_TAP="${BUMP_TAP:-$(printf '%s/%s' "$(printf '%s' "${BUMP_REPO%%/*}" | tr '[:upper:]' '[:lower:]')" "${BUMP_REPO#*/homebrew-}")}"
BUMP_RUN_URL="${GITHUB_SERVER_URL:-https://github.com}/$BUMP_REPO/actions/runs/${GITHUB_RUN_ID:-0}"
BUMP_SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
BUMP_LABEL="${BUMP_LABEL:-bump失败}"
BUMP_LABEL_COLOR="FBCA04"
BUMP_ASSIGNEE="${BUMP_ASSIGNEE:-Oscaner}"
BUMP_OPTIONS=(--verbose)
# Entries whose upstream a hosted runner cannot reach. `brew bump-*-pr` runs
# `brew audit --online` before it opens the pull request, and that audit fails
# on them (a homepage behind a WAF answers 403 to the runner); skip it there.
BUMP_OFFLINE="${OFFLINE_AUDIT:-}"
BUMP_MANUAL="${BUMP_MANUAL:-}"
# A mirror that has not synced a release yet, or an edge node still serving the
# previous object, answers 404 or resets the connection; both clear up on their
# own, so one failed download is retried before it is recorded as a failure.
BUMP_ATTEMPTS="${BUMP_ATTEMPTS:-3}"
BUMP_RETRY_SLEEP="${BUMP_RETRY_SLEEP:-90}"

# Per-kind vocabulary, filled in by bump_configure.
bump_kind=""
bump_livecheck_args=()
bump_edit_args=()

bump_bumped=()
bump_failed=()
bump_failed_versions=()
bump_failed_reasons=()
bump_skipped=0
bump_issues_file=""

bump_configure() {
  bump_kind="$1"
  case "$bump_kind" in
    cask)
      bump_livecheck_args=(--cask)
      bump_edit_args=(--cask)
      ;;
    formula)
      bump_livecheck_args=(--formula)
      # Not empty: `"${arr[@]}"` on an empty array is an unbound-variable error
      # under `set -u` in the bash 3.2 that ships with macOS runners.
      bump_edit_args=(--formula)
      ;;
    *)
      echo "unknown kind: $bump_kind" >&2
      return 1
      ;;
  esac
}

# The field livecheck reports this kind under (".cask" / ".formula").
bump_field() {
  jq -r --arg key "$bump_kind" "$1 | .[\$key]" <<<"$2"
}

# Between two entries the tap must be back at `origin/main`. `brew bump-*-pr`
# edits the entry and only then runs `git checkout --no-track -b <branch>
# origin/main`; if a pull request from an earlier entry (or from the previous
# run, still in flight when this one started) was merged meanwhile, that file
# differs in `origin/main` and the checkout refuses with "Your local changes to
# the following files would be overwritten". The worktree is then left dirty and
# every remaining entry fails the same way, so one duplicate turns into a run
# full of failures.
bump_sync_tap() {
  local tap_path branch
  tap_path=$(brew --repository "$BUMP_TAP") || return 0
  git -C "$tap_path" fetch --prune --quiet origin || return 0
  git -C "$tap_path" reset --hard --quiet origin/main || return 0
  git -C "$tap_path" clean -fdq || true
  # A branch left behind by an earlier attempt would make the next `checkout -b`
  # fail on its own, before any merge is involved.
  while read -r branch; do
    [ -n "$branch" ] || continue
    git -C "$tap_path" branch -D "$branch" >/dev/null 2>&1 || true
  done < <(git -C "$tap_path" for-each-ref --format='%(refname:short)' 'refs/heads/bump-*')
}

# What the entry on disk installs right now. Cheaper than another livecheck, and
# it answers the only question that matters after a sync: is there still
# something to bump?
bump_current_version() {
  brew info --json=v2 "${bump_edit_args[@]}" "$1" 2>/dev/null |
    jq -r 'if .casks then .casks[0].version else .formulae[0].versions.stable end' 2>/dev/null
}

# Failures that say "try again later" rather than "this entry is broken": a 404
# from a mirror that has not synced yet, a reset TLS handshake or an HTTP/2
# stream error from an edge node, a connection that timed out. Anything else --
# a checksum mismatch, a missing stanza, `brew audit` rejecting the new version --
# is a real defect and must be reported at once.
bump_is_transient() {
  grep -qE 'curl: \((22|28|35|56|92)\)|Download failed|HTTP/2 stream|Could not connect|Operation timed out|Connection timed out' <<<"$1"
}

# A previous run may already have opened the pull request for this bump. Running
# `brew bump-*-pr` again would push the same branch again and be rejected
# ("! [rejected] ... (fetch first)"), which is neither a failure of the entry nor
# worth a tracking issue. Match the branch name brew generates:
# `bump-<token>-<version>` (with an optional `-arm-only`/`-intel-only` suffix).
bump_existing_pr() {
  local token="$1"
  gh pr list --repo "$BUMP_REPO" --state open --limit 100 \
    --json number,headRefName 2>/dev/null |
    jq -r --arg p "bump-${token}" '.[] | select(.headRefName == $p or (.headRefName | startswith($p + "-"))) | .number' 2>/dev/null |
    head -1 || true
}

# Tell the caller what an already-open pull request needs.
#
# Returns 0 when there is nothing to do about it: its validation is still
# running or passed, or it failed before a single step ran -- a hosted runner
# can be unavailable long enough for the job to be failed without executing
# anything, and that kind of failure is simply rerun here.
#
# Returns 1 when its validation actually ran and failed: that is a defect in the
# pull request itself (a SHA-256 mismatch, an audit problem), and treating it as
# "ok" would leave the entry stuck behind a red pull request with nothing in the
# issue list to show for it.
bump_existing_pr_state() {
  local pr="$1" branch run steps outcome
  branch=$(gh pr view "$pr" --repo "$BUMP_REPO" --json headRefName --jq '.headRefName' 2>/dev/null || true)
  [ -n "$branch" ] || return 0
  outcome=$(gh run list --repo "$BUMP_REPO" --branch "$branch" --workflow validate --limit 1 \
    --json databaseId,conclusion --jq '.[0] | "\(.databaseId) \(.conclusion // "pending")"' 2>/dev/null || true)
  run=${outcome%% *}
  [ -n "$run" ] || return 0
  case "${outcome##* }" in
    failure) ;;
    *) return 0 ;;
  esac
  steps=$(gh api "repos/$BUMP_REPO/actions/runs/$run/jobs" --jq '.jobs[0].steps | length' 2>/dev/null || true)
  if [ "$steps" = "0" ]; then
    echo "> Re-running validate for PR #$pr (run $run): it failed before any step ran"
    gh run rerun "$run" --repo "$BUMP_REPO" >/dev/null 2>&1 || true
    return 0
  fi
  echo "> validate for PR #$pr (run $run) failed after running; it needs a look"
  return 1
}

# Same membership test as the validate workflow's offline list: names are the
# entry tokens, compared against the last path component of the full name.
bump_is_offline() {
  local item="${1##*/}" entry
  [ -n "$BUMP_OFFLINE" ] || return 1
  for entry in ${BUMP_OFFLINE//,/ }; do
    [ "$entry" = "$item" ] && return 0
  done
  return 1
}

bump_issue_for() {
  local item="${1##*/}" number
  # Exact title suffix: a substring search for `foo` also matches `foo-cn`.
  awk -F'\t' -v item="$item" '$2 == item { print $1; exit }' "$bump_issues_file"
}

# A fence only opens a code block at the start of its own line, so the body is
# assembled line by line instead of gluing `：``` inside the first sentence.
bump_body_with_block() {
  # The backticks are markdown fences, not command substitution.
  # shellcheck disable=SC2016
  printf '%s\n\n```\n%s\n```\n' "$1" "$2"
}

bump_report_failure() {
  local item="$1" reason="$2" number
  number=$(bump_issue_for "$item")
  if [ -n "$number" ]; then
    gh issue comment "$number" --repo "$BUMP_REPO" \
      --body "$(bump_body_with_block "仍在失败（[运行日志]($BUMP_RUN_URL)）。" "$reason")" >/dev/null || true
    echo "> Commented on issue #$number"
  else
    gh issue create --repo "$BUMP_REPO" --label "$BUMP_LABEL" --assignee "$BUMP_ASSIGNEE" \
      --title "bump 失败：${item##*/}" \
      --body "$(bump_body_with_block "自动创建：[运行日志]($BUMP_RUN_URL)
自动关闭条件：该 ${bump_kind} 的 livecheck 恢复后能正常 bump（或本来就无需 bump）。" "$reason")" \
      >/dev/null || echo "::warning::could not open issue for $item"
  fi
}

# An issue records "this entry cannot be bumped", so once livecheck resolves
# again the record is stale: either a bump went through, or upstream is already
# the cask's version. Leaving those open would pin a one-off livecheck blip
# (timeout, user agent fallback) to the issue list forever.
bump_report_success() {
  local item="$1" why="$2" number
  number=$(bump_issue_for "$item")
  [ -n "$number" ] || return 0
  gh issue close "$number" --repo "$BUMP_REPO" --reason completed \
    --comment "${why}（[运行日志]($BUMP_RUN_URL)），自动关闭。" >/dev/null || true
  echo "> Closed issue #$number"
}

bump_prepare_issue_tracking() {
  bump_issues_file=$(mktemp)
  trap 'rm -f "$bump_issues_file"' EXIT

  gh label create "$BUMP_LABEL" --repo "$BUMP_REPO" --color "$BUMP_LABEL_COLOR" \
    --description "brew bump 失败，需人工处理" --force >/dev/null 2>&1 || true

  # Abort instead of guessing: without the snapshot every failure would open a
  # duplicate issue next to the one that already tracks it.
  if ! gh issue list --repo "$BUMP_REPO" --state open --label "$BUMP_LABEL" --limit 1000 \
    --json number,title \
    --jq '.[] | "\(.number)\t\(.title | sub("^bump 失败： *"; ""))"' >"$bump_issues_file"; then
    echo "::error::could not list open '$BUMP_LABEL' issues; aborting to avoid duplicate issues"
    exit 1
  fi
}

# `brew livecheck` spends one request per entry with a hard 15s cap and no
# retries, so a runner-side network blip is indistinguishable from a broken
# entry. Retry the failures before reporting anything: a transient timeout must
# not open an issue or comment on an existing one.
bump_retry_livecheck() {
  local item_obj="$1" full_name result recovered
  full_name=$(bump_field . "$item_obj")
  for _ in 1 2; do
    sleep 5
    result=$(brew livecheck "${bump_livecheck_args[@]}" "$full_name" --json 2>/dev/null || true)
    recovered=$(jq -c '.[0] // empty' <<<"$result" 2>/dev/null || true)
    [ -n "$recovered" ] || continue
    [ "$(jq -r '.status // "ok"' <<<"$recovered")" = "error" ] && continue
    printf '%s\n' "$recovered"
    return 0
  done
  return 1
}

# Sets the globals the loop branches on. Bash cannot return several values, and
# a single `jq` call per field would be the only alternative.
bump_read_fields() {
  local obj="$1"
  status=$(jq -r '.status // "ok"' <<<"$obj")
  current=$(jq -r '.version.current' <<<"$obj")
  latest=$(jq -r '.version.latest' <<<"$obj")
  outdated=$(jq -r '.version.outdated' <<<"$obj")
  newer=$(jq -r '.version.newer_than_upstream' <<<"$obj")
}

bump_process() {
  local item_obj="$1" item retried message detail reason reason_short output

  item=$(bump_field . "$item_obj")
  bump_read_fields "$item_obj"

  echo "---"

  if [ "$status" = "error" ] && retried=$(bump_retry_livecheck "$item_obj"); then
    echo -e "$item: \033[0;33mlivecheck failed once, recovered on retry\033[0m"
    item_obj="$retried"
    bump_read_fields "$item_obj"
  fi

  if [ "$status" = "skipped" ]; then
    message=$(jq -r '.messages[0]' <<<"$item_obj")
    echo -e "$item: \033[0;31m$message\033[0m"
    bump_skipped=$((bump_skipped + 1))
    # `skip` is a decision written into the entry itself, not a flake: it says it
    # cannot be checked automatically, so a "cannot bump" issue is the expected
    # state and would otherwise stay open forever.
    bump_report_success "$item" "livecheck 已在条目中标记 skip（${message}），改为人工跟进"
    return 0
  fi

  if [ "$outdated" = "false" ]; then
    echo -e "$item: \033[0;32mUp-to-date\033[0m"
    bump_report_success "$item" "livecheck 已恢复，上游 ${current} 与条目一致，无需 bump"
    return 0
  fi

  if [ "$newer" = "true" ]; then
    echo -e "$item: \033[0;33mNewer than upstream\033[0m"
    return 0
  fi

  bump_sync_tap
  if [ "$(bump_current_version "$item")" = "$latest" ]; then
    echo -e "$item: \033[0;32mAlready at ${latest}\033[0m"
    bump_report_success "$item" "livecheck 已恢复，上游 ${latest} 与条目一致，无需 bump"
    return 0
  fi

  local existing_pr
  existing_pr=$(bump_existing_pr "${item##*/}")
  if [ -n "$existing_pr" ]; then
    echo -e "$item: \033[0;33mPR #${existing_pr} already open for ${latest}\033[0m"
    if bump_existing_pr_state "$existing_pr"; then
      bump_report_success "$item" "已有一个待合并的 bump PR（#${existing_pr}），跳过重复提交"
    else
      # The pull request exists but its validation ran and failed: that is a
      # real defect to surface, not a no-op. Report it so the issue list points
      # at the red pull request.
      bump_failed+=("$item")
      bump_failed_versions+=("$latest")
      bump_failed_reasons+=("validate 未通过，见 PR #${existing_pr}")
      bump_report_failure "$item" "已有 PR #${existing_pr}（${latest}），但它的 validate 跑过后失败 —— 需要人工查看：https://github.com/${BUMP_REPO}/pull/${existing_pr}"
    fi
    return 0
  fi

  echo "> Bumping $item from $current to $latest..."

  if [ "$latest" = "null" ]; then
    echo "$item_obj"
    cat "$(brew edit "${bump_edit_args[@]}" "$item" --print-path)"
    echo -e "\033[0;31m> Error: version.latest is null\033[0m"
    # Carry livecheck's own message (timeout, 404, ...) into the issue: the
    # generic sentence alone tells the maintainer nothing actionable.
    detail=$(jq -r '(.messages // []) | join("; ")' <<<"$item_obj")
    reason="version.latest is null (livecheck returned nothing)"
    [ -z "$detail" ] || reason="${reason}：${detail}"
    bump_failed+=("$item")
    bump_failed_versions+=("unknown")
    bump_failed_reasons+=("${reason//|/\\|}")
    bump_report_failure "$item" "$reason"
    return 0
  fi

  echo "* Running brew bump-${bump_kind}-pr $item --version=$latest ${BUMP_OPTIONS[*]}..."

  # Upstream flakiness (mirror 404, reset CDN connection, republished artifact)
  # must not abort the whole run: record it, keep bumping the rest, fail at the
  # end so the run stays visible. A failure that looks transient is retried
  # first, after restoring the worktree the failed attempt left behind.
  local attempt=1 bump_ok=0
  local bump_args=(--version="$latest" "${BUMP_OPTIONS[@]}")
  if bump_is_offline "$item"; then
    echo "- $item is in offline-audit: skipping bump's own online audit"
    bump_args+=(--no-audit)
  fi
  while [ "$attempt" -le "$BUMP_ATTEMPTS" ]; do
    if output=$(brew "bump-${bump_kind}-pr" "$item" "${bump_args[@]}" 2>&1); then
      bump_ok=1
      break
    fi
    if [ "$attempt" -lt "$BUMP_ATTEMPTS" ] && bump_is_transient "$output"; then
      echo "> Attempt $attempt failed transiently, retrying in ${BUMP_RETRY_SLEEP}s..."
      printf '%s\n' "$output" | tail -3
      sleep "$BUMP_RETRY_SLEEP"
      bump_sync_tap
      attempt=$((attempt + 1))
      continue
    fi
    break
  done

  if [ "$bump_ok" = "1" ]; then
    printf '%s\n' "$output"
    echo "> Done for $item"
    bump_bumped+=("$item")
    bump_report_success "$item" "已能正常 bump 到 ${latest}"
  else
    printf '%s\n' "$output"
    # Upstream failures arrive as a workflow command (`::error::...`) with the
    # newlines url-encoded, and the reason that matters is often the line *after*
    # the one naming the file (a 404 or a checksum mismatch). Keep a few lines for
    # the issue -- the thing a maintainer reads -- and reduce to one short line
    # only for the summary table cell, where a long reason breaks the markdown.
    reason=$(printf '%s\n' "$output" |
      grep -E 'Download failed|curl: \(|SHA-256 mismatch|is not reachable|differs from|exception while auditing|##\[error\]|::error::' |
      tail -n 5 |
      sed -e 's/^::error:://' -e 's/^##\[error\]//' -e 's/%0A/\n/g' -e 's/[[:space:]]*$//' || true)
    # `|| true` above matters: the pipeline exits non-zero when no known pattern
    # matched, and an assignment takes that status, so under `set -e` an
    # unfamiliar failure message would abort the whole run instead of being
    # reported -- no issue, no summary, and the remaining entries never bumped.
    reason=${reason:-unknown error}
    reason=$(printf '%s' "$reason" | head -c 1500)
    # The table cell has to stay one line, so mark a cut instead of ending it
    # mid-word: a silently truncated reason reads like a broken sentence.
    reason_short=$(printf '%s\n' "$reason" | head -1)
    if [ "${#reason_short}" -gt 200 ]; then
      reason_short="$(printf '%s' "$reason_short" | cut -c1-199)…"
    fi
    echo "::warning::bump failed for $item: $reason_short"
    bump_failed+=("$item")
    bump_failed_versions+=("$latest")
    bump_failed_reasons+=("${reason_short//|/\\|}")
    bump_report_failure "$item" "$reason"
  fi
}

bump_write_summary() {
  {
    echo "## bump 结果（${bump_kind}）"
    echo
    echo "- 已 bump：${#bump_bumped[@]}"
    echo "- 失败：${#bump_failed[@]}"
    echo "- livecheck skipped：$bump_skipped"
    echo
    if [ "${#bump_failed[@]}" -gt 0 ]; then
      echo "| 条目 | 目标版本 | 错误 |"
      echo "| --- | --- | --- |"
      for i in "${!bump_failed[@]}"; do
        echo "| \`${bump_failed[$i]##*/}\` | ${bump_failed_versions[$i]} | ${bump_failed_reasons[$i]} |"
      done
      echo
      echo "失败项均已登记到 [\`$BUMP_LABEL\`](https://github.com/$BUMP_REPO/labels/$(printf '%s' "$BUMP_LABEL" | jq -sRr @uri)) 标签的 issue；恢复后自动关闭。"
    else
      echo "本轮无失败。"
    fi
  } >>"$BUMP_SUMMARY"
}

# Entry point: `bump_main cask` / `bump_main formula`. Returns non-zero when at
# least one entry failed, which is what should turn the job red.
bump_main() {
  local items

  bump_configure "$1" || return 1
  bump_prepare_issue_tracking

  echo "> Running brew livecheck..."
  items=$(brew livecheck --tap "$BUMP_TAP" --extract-plist --full-name --json || echo "[]")

  while IFS= read -r item_obj; do
    bump_process "$item_obj"
  done < <(jq -c --arg key "$bump_kind" '.[] | select(.[$key] != null)' <<<"$items")

  echo "---"
  echo "bumped ${#bump_bumped[@]}, failed ${#bump_failed[@]}, skipped $bump_skipped"
  bump_write_summary

  [ "${#bump_failed[@]}" -eq 0 ]
}
