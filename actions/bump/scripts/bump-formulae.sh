#!/bin/bash
#
# Daily bump of the tap's formulae. Everything that is not kind-specific lives
# in bump-common.sh; this file only names the kind it handles.

set -euo pipefail

# shellcheck source=SCRIPTDIR/bump-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/bump-common.sh"

bump_main formula
