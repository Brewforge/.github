#!/bin/bash
#
# One discovery leg: run livecheck over the leg's qualified names, run
# `discover-entry.sh` for every outdated candidate, and emit the leg's proposal
# map plus one status line per entry.
#
# Environment:
#   LEG            linux | macos
#   TAP            tap the qualified names belong to
#   OFFLINE_AUDIT  entry names that take the `brew bump-cask-pr --no-audit` bypass
#   CASK_NAMES     space-separated qualified casks discovered by this leg
#   FORMULA_NAMES  space-separated qualified formulae discovered by this leg
#   OUT_DIR        output directory

set -euo pipefail

leg="${LEG:?set LEG to linux or macos}"
tap="${TAP:?set TAP}"
out_dir="${OUT_DIR:?set OUT_DIR}"
cask_names="${CASK_NAMES:-}"
formula_names="${FORMULA_NAMES:-}"
offline_audit="${OFFLINE_AUDIT:-}"

case "$leg" in
  linux | macos) ;;
  *)
    echo "unknown leg: $leg" >&2
    exit 2
    ;;
esac

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
status_file="${out_dir}/status-${leg}.jsonl"
bumps_file="${out_dir}/bumps-${leg}.json"

mkdir -p "$out_dir"
: >"$status_file"
printf '{}\n' >"$bumps_file"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

entry_in_offline_audit() {
  local entry="$1" listed
  [ -n "$offline_audit" ] || return 1
  for listed in ${offline_audit//,/ }; do
    [ "${listed##*/}" = "$entry" ] && return 0
  done
  return 1
}

# livecheck reports a single `version.latest`; an offline bypass for a cask that
# resolves a different version per architecture needs both, and those come from
# the cask's own variations, each carrying the arch token in its url.
cask_arch_versions() {
  local info
  if ! info=$(brew info --cask --json=v2 --variations -- "$1"); then
    return 0
  fi
  jq -r '
    def arch:
      (.url // "") as $url
      | if ($url | test("aarch64|(^|[^a-z])arm([^a-z]|$)"; "i")) then "arm"
        elif ($url | test("x86_64|amd64|(^|[^a-z])(x64|intel|x86)([^a-z]|$)"; "i")) then "intel"
        else ""
        end;
    .casks[0] as $cask
    | [{version: $cask.version, url: $cask.url}]
      + [($cask.variations // {})[] | {version: (.version // $cask.version), url: (.url // $cask.url)}]
    | map(. + {arch: arch})
    | (map(select(.arch == "arm")) | first) as $arm
    | (map(select(.arch == "intel")) | first) as $intel
    | if $arm != null and $intel != null
         and ($arm.version // "") != "" and ($intel.version // "") != ""
         and $arm.version != $intel.version
      then "\($arm.version)\t\($intel.version)"
      else empty
      end
  ' <<<"$info" || true
}

discover_candidate() {
  local kind="$1" entry="$2" latest="$3"
  local mode="main" qualified="${tap}/${entry}"
  local arch_versions version_arm="" version_intel="" record

  if [ "$kind" = "cask" ] && entry_in_offline_audit "$entry"; then
    mode="offline"
  fi

  if [ "$mode" = "offline" ]; then
    arch_versions=$(cask_arch_versions "$qualified")
    if [ -n "$arch_versions" ]; then
      IFS=$'\t' read -r version_arm version_intel <<<"$arch_versions"
      record=$(VERSION_LATEST="$latest" VERSION_ARM="$version_arm" VERSION_INTEL="$version_intel" \
        "$script_dir/discover-entry.sh" "$qualified" "$kind" "$mode" "$out_dir")
      printf '%s\n' "$record" >>"$status_file"
      return 0
    fi
  fi

  record=$(VERSION_LATEST="$latest" \
    "$script_dir/discover-entry.sh" "$qualified" "$kind" "$mode" "$out_dir")
  printf '%s\n' "$record" >>"$status_file"
}

run_livecheck() {
  local kind="$1" out="$2"
  shift 2
  local -a flags
  local rc=0

  case "$kind:$leg" in
    cask:macos) flags=(--cask --extract-plist) ;;
    cask:linux) flags=(--cask) ;;
    *) flags=(--formula) ;;
  esac

  brew livecheck --json "${flags[@]}" -- "$@" >"$out" || rc=$?

  # Homebrew prints the whole JSON array before exiting non-zero whenever any
  # entry's check raised (that entry carries `status: "error"`), so the array
  # is what the leg classifies and only an unparseable result truncates it.
  if ! jq -e 'type == "array"' "$out" >/dev/null 2>&1; then
    echo "livecheck for ${kind} produced no JSON array (exit ${rc})" >&2
    exit 1
  fi
  if [ "$rc" -ne 0 ]; then
    echo "livecheck for ${kind} exited ${rc}; classifying its JSON array" >&2
  fi
}

discover_kind() {
  local kind="$1" names="$2"
  local json="${work_dir}/${kind}-livecheck.json"
  local classified="${work_dir}/${kind}-classified.tsv"
  local retry_json="${work_dir}/${kind}-retry.json"
  local retry_classified="${work_dir}/${kind}-retry.tsv"
  local entry class detail
  local -a name_args
  local -a retry_args

  read -r -a name_args <<<"$names"
  run_livecheck "$kind" "$json" "${name_args[@]}"
  "$script_dir/classify-livecheck.sh" "$json" >"$classified"

  # A cross-border connect timeout surfaces as `status: "error"` for an entry
  # whose livecheck is fine (the same entry is ok on the next run, and locally).
  # Retry those entries once and replace their rows with the retry's result; an
  # entry still error after the retry stays a failure.
  retry_args=()
  while IFS=$'\t' read -r entry class _; do
    if [ "$class" = "error" ]; then
      retry_args+=("${tap}/${entry}")
    fi
  done <"$classified"
  if [ "${#retry_args[@]}" -gt 0 ]; then
    echo "retrying livecheck for ${#retry_args[@]} error entries in the ${kind} ${leg} leg" >&2
    run_livecheck "$kind" "$retry_json" "${retry_args[@]}"
    "$script_dir/classify-livecheck.sh" "$retry_json" >"$retry_classified"
    awk -F'\t' 'NR==FNR { if ($1 != "") keep[$1] = 1; next } !($1 in keep)' \
      "$retry_classified" "$classified" >"${classified}.kept"
    cat "$retry_classified" >>"${classified}.kept"
    mv "${classified}.kept" "$classified"
  fi

  while IFS=$'\t' read -r entry class detail; do
    [ -n "$entry" ] || continue
    if [ "$class" = "candidate" ]; then
      discover_candidate "$kind" "$entry" "$detail"
    else
      jq -cn --arg entry "$entry" --arg class "$class" --arg detail "$detail" \
        '{entry: $entry, class: $class, detail: $detail}' >>"$status_file"
    fi
  done <"$classified"
}

if [ "$leg" = "macos" ]; then
  if [ -n "$cask_names" ]; then
    discover_kind cask "$cask_names"
  fi
else
  if [ -n "$cask_names" ]; then
    discover_kind cask "$cask_names"
  fi
  if [ -n "$formula_names" ]; then
    discover_kind formula "$formula_names"
  fi
fi

proposal_entries=$(jq -r 'select(.class == "proposal") | .entry' "$status_file")
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  jq --arg entry "$entry" --slurpfile proposal "${out_dir}/proposals/${entry}.json" \
    '. + {($entry): $proposal[0]}' "$bumps_file" >"${work_dir}/bumps.json"
  mv "${work_dir}/bumps.json" "$bumps_file"
done <<<"$proposal_entries"
