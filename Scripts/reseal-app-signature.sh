#!/bin/zsh
#
# The runtime and command scripts rewrite the bundle on every build, but Xcode
# signs the wrapper only when its own inputs change, so a build that changed
# nothing else left a broken seal. Re-signs it then, keeping what Xcode set.

set -euo pipefail

APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"

if codesign --display "$APP" >/dev/null 2>&1 \
  && ! codesign --verify --strict "$APP" >/dev/null 2>&1; then
  IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY_NAME:-${CODE_SIGN_IDENTITY:--}}"
  codesign --force --timestamp=none --sign "$IDENTITY" \
    --preserve-metadata=identifier,entitlements,flags,runtime "$APP"
fi
