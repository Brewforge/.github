#!/bin/bash
#
# Publish one proposal: run `brew bump --commit-pr-from`, push the branch the
# command wrote, and open the pull request with the bot's token.
#
# Usage: bump-publish.sh <qualified> <cask|formula> <out-dir>
#
# Environment:
#   BUMPS_JSON      merged proposal map `{entry: proposal}`
#   GITHUB_OUTPUT   brew writes `branch` and `pr` here
#   HOMEBREW_GITHUB_API_TOKEN  bot identity for opening the pull request

set -euo pipefail

qualified="${1:?usage: bump-publish.sh <qualified> <cask|formula> <out-dir>}"
kind="${2:?usage: bump-publish.sh <qualified> <cask|formula> <out-dir>}"
out_dir="${3:?usage: bump-publish.sh <qualified> <cask|formula> <out-dir>}"
bumps_json="${BUMPS_JSON:?set BUMPS_JSON}"

case "$kind" in
  cask | formula) ;;
  *)
    echo "unknown kind: $kind" >&2
    exit 2
    ;;
esac

tap="${qualified%/*}"
entry="${qualified##*/}"
if [ -z "$tap" ] || [ -z "$entry" ] || [ "$tap" = "$qualified" ]; then
  echo "qualified name must be <tap>/<entry>: $qualified" >&2
  exit 2
fi
if [ ! -f "$bumps_json" ]; then
  echo "bumps json not found: $bumps_json" >&2
  exit 2
fi

github_output="${GITHUB_OUTPUT:-}"

write_result() {
  local json="$1"
  mkdir -p "${out_dir}/publish"
  printf '%s\n' "$json" >"${out_dir}/publish/${entry}.json"
}

first_line() {
  local text
  text=$(printf '%s\n' "$1" | tr -d '\r')
  grep -m1 '[^[:space:]]' <<<"$text" || true
}

fail_publish() {
  local step="$1" output="$2" code="$3" first
  first=$(first_line "$output")
  [ -n "$first" ] || first="exit ${code}"
  write_result "$(jq -cn --arg entry "$entry" --arg reason "publish ${step}: ${first}" \
    '{entry: $entry, ok: false, reason: $reason}')"
  exit 0
}

output_value() {
  local key="$1"
  [ -n "$github_output" ] && [ -f "$github_output" ] || return 0
  sed -n "s/^${key}=//p" "$github_output" | tail -n 1
}

rc=0
output=$(brew bump "--tap=${tap}" "--${kind}" "--commit-pr-from=${bumps_json}" -- "$entry" 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then
  [ -z "$output" ] || printf '%s\n' "$output" >&2
  fail_publish commit-pr-from "$output" "$rc"
fi
[ -z "$output" ] || printf '%s\n' "$output" >&2

branch=$(output_value branch)
pr_json=$(output_value pr)
if [ -z "$branch" ] || [ -z "$pr_json" ]; then
  write_result "$(jq -cn --arg entry "$entry" \
    '{entry: $entry, ok: true, class: "already-open-pr"}')"
  exit 0
fi
if ! title=$(jq -er '.title' <<<"$pr_json" 2>/dev/null) ||
  ! body=$(jq -er '.body' <<<"$pr_json" 2>/dev/null); then
  echo "unparsable pr payload in brew bump output: ${pr_json}" >&2
  exit 2
fi

# `bump-<entry>-<version>` is a bot-owned branch rebuilt from the same base on
# every run, so a branch left behind by a run that pushed and then failed to
# open the pull request has to be overwritten. The runner keeps no
# remote-tracking ref for it, which would make `--force-with-lease` reject the
# push for a missing expected value.
rc=0
output=$(git push --force origin "$branch" 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then
  [ -z "$output" ] || printf '%s\n' "$output" >&2
  fail_publish push "$output" "$rc"
fi
[ -z "$output" ] || printf '%s\n' "$output" >&2

rc=0
output=$(GH_TOKEN="${HOMEBREW_GITHUB_API_TOKEN:-}" \
  gh pr create --head "$branch" --base main --title "$title" --body "$body" 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then
  [ -z "$output" ] || printf '%s\n' "$output" >&2
  fail_publish open-pr "$output" "$rc"
fi
[ -z "$output" ] || printf '%s\n' "$output" >&2

version=$(jq -r --arg entry "$entry" '.[$entry].version // empty' "$bumps_json")
write_result "$(jq -cn --arg entry "$entry" --arg version "$version" \
  '{entry: $entry, ok: true, version: $version}')"
