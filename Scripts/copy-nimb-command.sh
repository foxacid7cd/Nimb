#!/bin/zsh
#
# Copies the nimb command into Nimb.app/Contents/Resources/bin, where the
# Install Command menu item links to it from.

set -euo pipefail

DESTINATION_DIR="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Resources/bin"
mkdir -p "$DESTINATION_DIR"
install -m 0755 "$PROJECT_DIR/Nimb/bin/nimb" "$DESTINATION_DIR/nimb"
