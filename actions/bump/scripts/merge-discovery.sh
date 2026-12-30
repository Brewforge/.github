#!/bin/bash
#
# Merge the discovery legs into one proposal map, one discovery summary, and
# the publish matrix entries.
#
# Usage: merge-discovery.sh <legs-dir>
#
# Environment: GITHUB_OUTPUT (optional) receives `entries` and `has_entries`.

set -euo pipefail

legs_dir="${1:?usage: merge-discovery.sh <legs-dir>}"
if [ ! -d "$legs_dir" ]; then
  echo "legs dir not found: $legs_dir" >&2
  exit 2
fi

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

bumps_file="${work_dir}/bumps.json"
printf '{}\n' >"$bumps_file"

shopt -s nullglob
bump_files=("$legs_dir"/bumps-*.json)
status_files=("$legs_dir"/status-*.jsonl)

# Each entry belongs to exactly one leg; a key in both legs would let one
# proposal silently replace the other in the publish map.
if [ "${#bump_files[@]}" -gt 0 ]; then
  for bump_file in "${bump_files[@]}"; do
    if ! jq -e 'type == "object"' "$bump_file" >/dev/null; then
      echo "proposal map is not a JSON object: $bump_file" >&2
      exit 1
    fi
    duplicates=$(jq -rn --slurpfile merged "$bumps_file" --slurpfile leg "$bump_file" '
      $merged[0] as $m
      | $leg[0] | keys[] | select(. as $k | $m | has($k))
    ')
    if [ -n "$duplicates" ]; then
      while IFS= read -r key; do
        printf 'duplicate proposal key: %s\n' "$key" >&2
      done <<<"$duplicates"
      exit 1
    fi
    jq -n --slurpfile merged "$bumps_file" --slurpfile leg "$bump_file" \
      '$merged[0] + $leg[0]' >"${work_dir}/bumps.next"
    mv "${work_dir}/bumps.next" "$bumps_file"
  done
fi

status_source="${work_dir}/status.jsonl"
: >"$status_source"
if [ "${#status_files[@]}" -gt 0 ]; then
  for status_file in "${status_files[@]}"; do
    cat "$status_file" >>"$status_source"
  done
fi

jq -s '.' "$status_source" >"${work_dir}/status.json"

# Livecheck `error` rows and per-entry `failure` rows are both discovery
# failures; every other class except `proposal` is a nonfailure.
jq '
  def is_failure: .class == "failure" or .class == "error";
  {
    proposals: [ .[] | select(.class == "proposal") | .entry ],
    failures: [ .[] | select(is_failure) | {entry, reason: .detail} ],
    nonfailures: [
      .[] | select(.class != "proposal" and (is_failure | not)) | {entry, class, detail}
    ]
  }
' "${work_dir}/status.json" >"${work_dir}/discovery-status.json"

jq -c --slurpfile bumps "$bumps_file" '
  def kind($proposal):
    ($proposal | has("casks")) as $is_cask
    | ($proposal | has("formulae")) as $is_formula
    | if $is_cask and ($is_formula | not) then "cask"
      elif $is_formula and ($is_cask | not) then "formula"
      else error("proposal has no unambiguous casks/formulae key: \($proposal | keys)")
      end;
  .proposals
  | map(. as $entry
        | if ($bumps[0] | has($entry)) then
            {entry: $entry, kind: kind($bumps[0][$entry])}
          else
            error("proposal status has no proposal object: \($entry)")
          end)
' "${work_dir}/discovery-status.json" >"${work_dir}/entries.json"

mv "$bumps_file" bumps.json
mv "${work_dir}/discovery-status.json" discovery-status.json

entries=$(cat "${work_dir}/entries.json")
has_entries=false
if [ "$entries" != "[]" ]; then
  has_entries=true
fi
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    printf 'entries=%s\n' "$entries"
    printf 'has_entries=%s\n' "$has_entries"
  } >>"$GITHUB_OUTPUT"
fi
