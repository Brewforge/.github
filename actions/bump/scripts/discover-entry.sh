#!/bin/bash
#
# Run one entry's per-entry bump and classify the outcome into one cell:
# `proposal`, `cooldown`, `throttle` or `failure`.
#
# Usage: discover-entry.sh <qualified> <cask|formula> <main|offline> <out-dir>
#
# Environment:
#   VERSION_LATEST  offline bypass `--version=` (livecheck's `version.latest`)
#   VERSION_ARM     offline per-arch bypass `--version-arm=`
#   VERSION_INTEL   offline per-arch bypass `--version-intel=`

set -euo pipefail

qualified="${1:?usage: discover-entry.sh <qualified> <cask|formula> <main|offline> <out-dir>}"
kind="${2:?usage: discover-entry.sh <qualified> <cask|formula> <main|offline> <out-dir>}"
mode="${3:?usage: discover-entry.sh <qualified> <cask|formula> <main|offline> <out-dir>}"
out_dir="${4:?usage: discover-entry.sh <qualified> <cask|formula> <main|offline> <out-dir>}"

case "$kind" in
  cask | formula) ;;
  *)
    echo "unknown kind: $kind" >&2
    exit 2
    ;;
esac

case "$mode" in
  main | offline) ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 2
    ;;
esac

entry="${qualified##*/}"

# A fresh directory per entry: an existing `{entry}.json` must come from this
# invocation, not from an earlier run.
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

brew_args=()
if [ "$mode" = "main" ]; then
  brew_args=(bump "--${kind}" "--write-pr-to=${work_dir}" -- "$qualified")
else
  if [ "$kind" != "cask" ]; then
    echo "offline mode only applies to casks: $qualified" >&2
    exit 2
  fi
  brew_args=(bump-cask-pr --no-audit "--write-pr-to=${work_dir}")
  if [ -n "${VERSION_ARM:-}" ] || [ -n "${VERSION_INTEL:-}" ]; then
    if [ -z "${VERSION_ARM:-}" ] || [ -z "${VERSION_INTEL:-}" ]; then
      echo "per-arch offline mode needs both VERSION_ARM and VERSION_INTEL" >&2
      exit 2
    fi
    brew_args+=("--version-arm=${VERSION_ARM}" "--version-intel=${VERSION_INTEL}")
  elif [ -n "${VERSION_LATEST:-}" ]; then
    brew_args+=("--version=${VERSION_LATEST}")
  else
    echo "offline mode needs VERSION_LATEST or both VERSION_ARM and VERSION_INTEL" >&2
    exit 2
  fi
  brew_args+=(-- "$qualified")
fi

if output=$(brew "${brew_args[@]}" 2>&1); then
  status=0
else
  status=$?
fi
if [ -n "$output" ]; then
  printf '%s\n' "$output" >&2
fi

class=""
detail=""
proposal_file="${work_dir}/${entry}.json"

if [ "$status" -eq 0 ]; then
  if [ -f "$proposal_file" ]; then
    class="proposal"
    mkdir -p "${out_dir}/proposals"
    cp "$proposal_file" "${out_dir}/proposals/${entry}.json"
  else
    class="cooldown"
  fi
else
  matched=$(grep -m1 'should only be updated every' <<<"$output" || true)
  if [ -n "$matched" ]; then
    class="throttle"
    detail="$matched"
  else
    class="failure"
    detail=$(grep -m1 '^Error:' <<<"$output" || true)
    if [ -z "$detail" ]; then
      detail=$(printf '%s\n' "$output" | grep -v '^[[:space:]]*$' | tail -n 1 || true)
    fi
  fi
fi

jq -cn --arg entry "$entry" --arg class "$class" --arg detail "$detail" \
  '{entry: $entry, class: $class, detail: $detail}'
