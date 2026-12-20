#!/bin/zsh
#
# Prints the CHANGELOG.md section of the version given.

set -euo pipefail

awk -v version="$1" '
  index($0, "## [" version "]") == 1 { found = 1; next }
  found && (/^## / || /^\[[^]]*\]: /) { exit }
  found { print }
' "${0:a:h}/../CHANGELOG.md"
