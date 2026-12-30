#!/bin/bash
#
# Enumerate one tap's casks and formulae and split the casks by livecheck
# strategy: `strategy :extract_plist` needs macOS to resolve, every other
# strategy stays on Linux.
#
# Environment: TAP (brew tap name, e.g. `brewforge/chinese`), TAP_PATH (tap
# checkout on disk), GITHUB_OUTPUT.

set -euo pipefail

tap="${TAP:?set TAP}"
tap_path="${TAP_PATH:?set TAP_PATH}"

# The livecheck block ends at the `end` sharing its indentation, so a nested
# `strategy ... do ... end` cannot close it early.
cask_is_extract_plist() {
  awk '
    /^[[:space:]]*livecheck do([[:space:]]|$)/ {
      match($0, /^[[:space:]]*/)
      indent = RLENGTH
      inside = 1
      next
    }
    inside {
      match($0, /^[[:space:]]*/)
      if (RLENGTH == indent && $0 ~ /^[[:space:]]*end[[:space:]]*$/) {
        inside = 0
        next
      }
      if ($0 ~ /^[[:space:]]*strategy[[:space:]]*\(?[[:space:]]*:extract_plist([^[:alnum:]_]|$)/) found = 1
    }
    END { exit(found ? 0 : 1) }
  ' "$1"
}

casks_macos=""
casks_linux=""
linux_formulae=""

add_name() {
  local current="$1" name="$2"
  if [ -n "$current" ]; then
    printf '%s %s' "$current" "$name"
  else
    printf '%s' "$name"
  fi
}

if [ -d "$tap_path/Casks" ]; then
  cask_files=$(find "$tap_path/Casks" -type f -name '*.rb' | sort)
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    entry="$(basename "$file" .rb)"
    qualified="${tap}/${entry}"
    if cask_is_extract_plist "$file"; then
      casks_macos=$(add_name "$casks_macos" "$qualified")
    else
      casks_linux=$(add_name "$casks_linux" "$qualified")
    fi
  done <<< "$cask_files"
fi

if [ -d "$tap_path/Formula" ]; then
  formula_files=$(find "$tap_path/Formula" -type f -name '*.rb' | sort)
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    entry="$(basename "$file" .rb)"
    linux_formulae=$(add_name "$linux_formulae" "${tap}/${entry}")
  done <<< "$formula_files"
fi

bool() {
  if [ -n "$1" ]; then printf 'true'; else printf 'false'; fi
}

output=$(
  printf 'casks_macos=%s\n' "$casks_macos"
  printf 'casks_linux=%s\n' "$casks_linux"
  printf 'linux_formulae=%s\n' "$linux_formulae"
  printf 'has_macos=%s\n' "$(bool "$casks_macos")"
  printf 'has_linux_casks=%s\n' "$(bool "$casks_linux")"
  printf 'has_linux_formulae=%s\n' "$(bool "$linux_formulae")"
)

printf '%s\n' "$output"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf '%s\n' "$output" >>"$GITHUB_OUTPUT"
fi
