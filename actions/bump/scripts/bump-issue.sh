#!/bin/bash
#
# Drive the `bump失败` issue state machine for one run: a failing entry (from
# discovery or publish) keeps one tracking issue open whose reason code block
# first line is the current failure reason, and a non-failure entry closes its
# open issue with the reason text.
#
# Usage: bump-issue.sh <discovery-status.json> <publish-dir>
#
# Environment:
#   LABEL     label marking the tracking issues
#   ASSIGNEE  assignee for newly opened issues
#   RUN_URL   run log link recorded in the issue body

# Backticks in single-quoted strings are Markdown code fences, not
# command substitution.
# shellcheck disable=SC2016

set -euo pipefail

status_file="${1:?usage: bump-issue.sh <discovery-status.json> <publish-dir>}"
publish_dir="${2:?usage: bump-issue.sh <discovery-status.json> <publish-dir>}"
label="${LABEL:?set LABEL}"
assignee="${ASSIGNEE:?set ASSIGNEE}"
run_url="${RUN_URL:?set RUN_URL}"

if [ ! -f "$status_file" ]; then
  echo "discovery status not found: $status_file" >&2
  exit 2
fi
if [ ! -d "$publish_dir" ]; then
  echo "publish dir not found: $publish_dir" >&2
  exit 2
fi

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

jq -e '
  type == "object"
  and (.proposals | type == "array" and all(type == "string"))
  and (.failures | type == "array" and all(
        type == "object" and (.entry | type == "string") and (.reason | type == "string")))
  and (.nonfailures | type == "array" and all(
        type == "object" and (.entry | type == "string")
        and (.class | type == "string") and (.detail | type == "string")))
' "$status_file" >/dev/null || {
  echo "unexpected discovery status shape: $status_file" >&2
  exit 2
}

publish_file="${work_dir}/publish.json"
printf '{}\n' >"$publish_file"
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  result="${publish_dir}/${entry}.json"
  if [ ! -f "$result" ]; then
    echo "notice: ${entry} publish result missing — skipped"
    continue
  fi
  if ! jq -e --arg entry "$entry" '.entry == $entry and (.ok | type == "boolean")' "$result" >/dev/null; then
    echo "unexpected publish result: $result" >&2
    exit 2
  fi
  jq --arg entry "$entry" --slurpfile result "$result" \
    '. + {($entry): $result[0]}' "$publish_file" >"${work_dir}/publish.next"
  mv "${work_dir}/publish.next" "$publish_file"
done < <(jq -r '.proposals[]' "$status_file")

plan_file="${work_dir}/plan.jsonl"
jq -c --slurpfile publish "$publish_file" '
  def failure_fallback: "failure: no output";

  def close_text:
    if .class == "uptodate" then "已是最新（livecheck 无更新）"
    elif .class == "skipped" then (if .detail == "" then "skipped" else "skipped: \(.detail)" end)
    elif .class == "disabled" then "disabled"
    elif .class == "deprecated" then "deprecated"
    elif .class == "latest" then "version :latest"
    elif .class == "unversioned" then "unversioned"
    elif .class == "versioned" then "versioned"
    elif .class == "cooldown" then "cooldown / 已有 bump PR，未开新单"
    elif .class == "throttle" then (if .detail == "" then "throttle" else "throttle: \(.detail)" end)
    else error("unknown non-failure class: \(.class)")
    end;

  ($publish[0]) as $publish
  | [ (.proposals[] as $entry
      | select($publish | has($entry))
      | $publish[$entry] as $result
      | if $result.ok then
          if $result.class == "already-open-pr" then
            {entry: $entry, kind: "close", text: "已有 open 的 bump PR"}
          elif ($result.version // "") != "" then
            {entry: $entry, kind: "close", text: "已升级到 \($result.version)"}
          else
            error("publish success has no version: \($entry)")
          end
        else
          {entry: $entry, kind: "failure", text: ($result.reason // "")}
        end)
    , (.failures[] | {entry: .entry, kind: "failure", text: .reason})
    , (.nonfailures[] | . + {kind: "close", text: close_text} | {entry, kind, text})
    ]
  | map(
      if .kind == "failure" then
        .text |= ((gsub("\r"; "") | split("\n")[0]) // "")
        | if .text == "" then .text = failure_fallback else . end
      else . end)
  | if any(.text == "") then error("empty close text") else . end
  | if (map(.entry) | length) != (map(.entry) | unique | length) then
      error("duplicate entries across discovery status sections")
    else . end
  | .[]
' "$status_file" >"$plan_file"

issue_title() {
  printf 'bump 失败：%s' "$1"
}

issue_list() {
  gh issue list --state all --label "$label" --limit 1000 \
    --json number,title,state,body
}

# One locator shared by reason_class and rewrite_body so the class compared is
# the class rewritten; the first-fence fallback serves legacy bodies whose
# heading was never added.
reason_block_jq='
  def fence: test("^\\s*```");
  def heading: test("^\\s*#{1,6}\\s");
  def reason_heading: test("^\\s*## 失败原因\\s*$");
  def heading_at($lines):
    [range(0; $lines | length) | select($lines[.] | reason_heading)]
    | if length > 0 then .[0] else null end;
  def reason_fence($lines):
    heading_at($lines) as $start
    | if $start != null then
        ([range($start + 1; $lines | length) | select($lines[.] | heading)]) as $next
        | (if ($next | length) > 0 then $next[0] else ($lines | length) end) as $stop
        | ([range($start + 1; $stop) | select($lines[.] | fence)]) as $in_section
        | if ($in_section | length) > 0 then $in_section[0] else null end
      else
        ([range(0; $lines | length) | select($lines[.] | fence)]) as $fences
        | if ($fences | length) > 0 then $fences[0] else null end
      end;
'

reason_class() {
  jq -rn --arg body "$1" "${reason_block_jq}"'
    ($body | split("\n")) as $lines
    | reason_fence($lines) as $at
    | if $at != null
         and ($at + 1) < ($lines | length)
         and ($lines[$at + 1] | fence | not)
      then $lines[$at + 1]
      else ""
      end
  '
}

rewrite_body() {
  jq -rn --arg body "$1" --arg reason "$2" "${reason_block_jq}"'
    ($body | split("\n")) as $lines
    | reason_fence($lines) as $at
    | heading_at($lines) as $heading
    | if $at != null
         and ($at + 1) < ($lines | length)
         and ($lines[$at + 1] | fence | not)
      then
        ($lines[0:$at + 1] + [$reason] + $lines[$at + 2:]) | join("\n")
      elif $at != null then
        ($lines[0:$at + 1] + [$reason] + $lines[$at + 1:]) | join("\n")
      elif $heading != null then
        ($lines[0:$heading + 1] + ["", "```", $reason, "```"] + $lines[$heading + 1:])
        | join("\n")
      elif $body == "" then
        "```\n" + $reason + "\n```\n"
      elif ($body | endswith("\n")) then
        $body + "\n```\n" + $reason + "\n```\n"
      else
        $body + "\n\n```\n" + $reason + "\n```\n"
      end
  '
}

new_issue_body() {
  printf '自动跟踪 `%s` 的 bump 失败。\n自动关闭条件：该条目升级成功或进入非失败状态后，本 issue 自动关闭。\n运行日志：%s\n\n## 失败原因\n\n```\n%s\n```\n' \
    "$1" "$run_url" "$2"
}

reason_comment() {
  if [ -n "$1" ]; then
    printf '失败原因变化：%s → %s\n\n运行日志：%s\n' "$1" "$2" "$run_url"
  else
    printf '失败原因：%s\n\n运行日志：%s\n' "$2" "$run_url"
  fi
}

apply_failure() {
  local entry="$1" reason="$2"
  local title issues selected number state old_body old_class
  title=$(issue_title "$entry")
  if ! issues=$(issue_list); then
    echo "could not list '$label' issues for $entry" >&2
    exit 1
  fi
  selected=$(jq -c --arg title "$title" '
    [ .[] | select(.title == $title) ] as $matching
    | [ $matching[] | select((.state | ascii_upcase) == "OPEN") ] as $open
    | if ($open | length) > 0 then ($open | max_by(.number))
      elif ($matching | length) > 0 then ($matching | max_by(.number))
      else null
      end
  ' <<<"$issues")

  if [ "$selected" = "null" ]; then
    gh issue create --label "$label" --assignee "$assignee" --title "$title" \
      --body "$(new_issue_body "$entry" "$reason")"
    return 0
  fi

  number=$(jq -r '.number' <<<"$selected")
  state=$(jq -r '.state | ascii_upcase' <<<"$selected")
  old_body=$(jq -r '.body // ""' <<<"$selected")
  old_class=$(reason_class "$old_body")

  if [ "$state" != "OPEN" ]; then
    gh issue reopen "$number"
  fi
  if [ "$old_class" != "$reason" ]; then
    gh issue comment "$number" --body "$(reason_comment "$old_class" "$reason")"
  fi
  gh issue edit "$number" --body "$(rewrite_body "$old_body" "$reason")"
}

apply_close() {
  local entry="$1" text="$2"
  local title issues numbers number
  title=$(issue_title "$entry")
  if ! issues=$(issue_list); then
    echo "could not list '$label' issues for $entry" >&2
    exit 1
  fi
  numbers=$(jq -r --arg title "$title" '
    .[] | select(.title == $title and ((.state | ascii_upcase) == "OPEN")) | .number
  ' <<<"$issues")
  while IFS= read -r number; do
    [ -n "$number" ] || continue
    gh issue close "$number" --reason completed --comment "$text"
  done <<<"$numbers"
}

while IFS= read -r record; do
  [ -n "$record" ] || continue
  kind=$(jq -r '.kind' <<<"$record")
  entry=$(jq -r '.entry' <<<"$record")
  text=$(jq -r '.text' <<<"$record")
  case "$kind" in
    failure) apply_failure "$entry" "$text" ;;
    close) apply_close "$entry" "$text" ;;
    *)
      echo "unknown plan kind: $kind" >&2
      exit 2
      ;;
  esac
done <"$plan_file"
