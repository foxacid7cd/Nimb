#!/bin/zsh
# SPDX-License-Identifier: MIT
#
# Checks the app in .build/export before it is released, and writes SHA256SUMS
# beside its zip.
#
#   Scripts/check-export.sh VERSION

set -euo pipefail

cd ${0:A:h:h}/.build/export
app=Nimb.app
zip=Nimb-$1-universal.zip

fail() {
  print -u2 -r -- "$1"
  exit 1
}

[[ -f $zip ]] || fail "$zip is missing"
codesign --verify --strict --deep $app

version=$(plutil -extract CFBundleShortVersionString raw $app/Contents/Info.plist)
[[ $version == $1 ]] || fail "The app is version $version, not $1"

[[ $(plutil -extract SUFeedURL raw $app/Contents/Info.plist) == https://* ]] \
  || fail "The app has no Sparkle feed URL"

for file in $app/**/*(.D); do
  [[ $(file -b $file) == Mach-O* ]] || continue
  archs=$(lipo -archs $file)
  [[ $archs == *arm64* && $archs == *x86_64* ]] || fail "$file is only $archs"
done

# Anything but system libraries would be missing on a Mac without Homebrew.
if otool -L $app/Contents/MacOS/nvim | grep -E '^[[:space:]]' | grep -vE '^[[:space:]]+(/usr/lib/|/System/)'; then
  fail "nvim links libraries outside the system"
fi

shasum -a 256 $zip | tee SHA256SUMS
