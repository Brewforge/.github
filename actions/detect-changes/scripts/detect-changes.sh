#!/bin/bash
#
# Which tap entries a pull request touched, and which of them moved their
# download metadata -- only those are worth installing.
#
# Reads the diff rather than the whole file, so a style-only edit stays cheap.
# A change inside `livecheck do ... end` is deliberately NOT download metadata:
# the livecheck URL is a checkable address, not the artifact, so fixing one must
# not pull the whole dependency tree in.
#
# Environment: BASE_SHA (exact base commit, preferred), BASE_REF (default main),
# GITHUB_OUTPUT.

set -euo pipefail

# `pull_request.base.sha` is the base tip recorded with the event, and it goes
# stale while a pull request sits: once main moves on, the three-dot diff from
# it also carries every entry main changed since (a PR adding one cask showed
# six casks in the changed list, and an unrelated outdated cask failed the
# online audit). The fetched `origin/<base>` is current, and for the
# `refs/pull/N/merge` commit the merge-base against it is the tip the merge was
# built on, so the diff is the pull request's own change again.
if git rev-parse --verify --quiet "refs/remotes/origin/${BASE_REF:-main}" >/dev/null; then
  base="origin/${BASE_REF:-main}"
else
  base="${BASE_SHA:-origin/${BASE_REF:-main}}"
fi
range="${base}...HEAD"

# Line numbers of one side of a unified diff: what the change added (new) or
# removed (old).
changed_lines() {
  git diff -U0 "$range" -- "$1" | awk -v side="$2" '
    /^@@/ {
      token = (side == "new" ? $3 : $2)
      split(token, parts, ",")
      start = substr(parts[1], 2) + 0
      count = (parts[2] == "" ? 1 : parts[2])
      for (i = 0; i < count; i++) print start + i
    }'
}

# Text of the given line numbers, with everything inside a `livecheck do ... end`
# block dropped. The block ends at the `end` sharing its indentation, which is
# what keeps the nested `strategy ... do` blocks inside it from closing it early.
outside_livecheck() {
  # The line numbers arrive space-separated: `-v` does not survive a value that
  # contains newlines (awk reads them as escapes and refuses).
  awk -v want="$(printf '%s\n' "$2" | tr '\n' ' ')" '
    BEGIN {
      n = split(want, list, " ")
      for (i = 1; i <= n; i++) if (list[i] != "") keep[list[i]] = 1
    }
    /^[[:space:]]*livecheck do([[:space:]]|$)/ {
      match($0, /^[[:space:]]*/)
      indent = RLENGTH
      inside = 1
      next
    }
    inside {
      match($0, /^[[:space:]]*/)
      if (RLENGTH == indent && $0 ~ /^[[:space:]]*end[[:space:]]*$/) inside = 0
      next
    }
    keep[FNR] { print }
  ' "$1"
}

# Whether the artifact the entry downloads changed. Removed lines are read from
# the base revision, so a deleted `url` counts as well: it is the same edit as
# replacing one.
metadata_moved() {
  local file="$1" added removed old_file
  added=$(outside_livecheck "$file" "$(changed_lines "$file" new)")

  old_file=$(mktemp)
  # A renamed or added file has no base revision; an empty side is correct there.
  git show "$base:$file" >"$old_file" 2>/dev/null || : >"$old_file"
  removed=$(outside_livecheck "$old_file" "$(changed_lines "$file" old)")
  rm -f "$old_file"

  # A here-string instead of a pipe into `grep -q`: with `pipefail`, grep
  # exiting on its first match can send SIGPIPE to the writer and flip the
  # pipeline to non-zero.
  grep -qE '(url|sha256|version|tag|revision|branch)' <<<"$(printf '%s\n%s\n' "$added" "$removed")"
}

files=$(git diff --name-only --diff-filter=ACMR "$range" -- Casks Formula | sort -u)
echo "Changed files:"
printf '%s\n' "$files"

formulae=""
casks=""
install_formulae=""
install_casks=""
for file in $files; do
  token=$(basename "$file" .rb)
  case "$file" in
    Formula/*) formulae="$formulae $token" ;;
    Casks/*) casks="$casks $token" ;;
  esac
  if metadata_moved "$file"; then
    case "$file" in
      Formula/*) install_formulae="$install_formulae $token" ;;
      Casks/*) install_casks="$install_casks $token" ;;
    esac
  fi
done

{
  echo "formulae=${formulae# }"
  echo "casks=${casks# }"
  echo "install_formulae=${install_formulae# }"
  echo "install_casks=${install_casks# }"
} >>"${GITHUB_OUTPUT:-/dev/stdout}"
