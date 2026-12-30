#!/bin/bash
#
# Classify a `brew livecheck --json` result array into the closed set of
# discovery classes, one TSV row per entry: `entry<TAB>class<TAB>detail`.
#
# Usage: classify-livecheck.sh <livecheck.json>

set -euo pipefail

input="${1:?usage: classify-livecheck.sh <livecheck.json>}"

jq -r '
  .[]
  | (.cask // .formula // "") as $entry
  | if has("status") then
      .status as $class
      | (if $class == "error" or $class == "skipped" then (.messages[0] // "") else "" end) as $detail
      | [$entry, $class, $detail]
    elif .version.outdated == true then
      [$entry, "candidate", ((.version.latest // "") | tostring)]
    else
      [$entry, "uptodate", ((.version.current // "") | tostring)]
    end
  | @tsv
' "$input"
