#!/bin/zsh
# SPDX-License-Identifier: MIT
#
# Builds Neovim for each architecture given, and installs it into a prefix with
# its executables merged into universal binaries.
#
#   Scripts/build-neovim.sh PREFIX ARCH...

set -euo pipefail

root=${0:A:h:h}
source=$root/Third-Party/neovim
work=$root/.build/neovim
prefix=$1
shift
architectures=("$@")

for arch in $architectures; do
  dir=$work/$arch
  mkdir -p $dir
  # LuaJIT's make takes only CC, so the architecture goes in the compiler. Tools
  # built for Intel run under Rosetta.
  print -r -- '#!/bin/sh' > $dir/cc
  print -r -- "exec /usr/bin/clang -arch $arch \"\$@\"" >> $dir/cc
  chmod +x $dir/cc
  export CC=$dir/cc CMAKE_OSX_ARCHITECTURES=$arch

  cmake -S $source/cmake.deps -B $dir/deps -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D CMAKE_FIND_FRAMEWORK=NEVER
  cmake --build $dir/deps
  # Without libintl, as Neovim's own macOS releases are, so nvim links nothing
  # from Homebrew.
  cmake -S $source -B $dir/build -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D CMAKE_FIND_FRAMEWORK=NEVER \
    -D ENABLE_LIBINTL=OFF -D DEPS_PREFIX=$dir/deps/usr \
    -D CMAKE_INSTALL_PREFIX=$dir/install
  cmake --build $dir/build
  rm -rf $dir/install
  cmake --install $dir/build
done

rm -rf $prefix
mkdir -p $prefix:h
cp -R $work/$architectures[1]/install $prefix
if (( $#architectures > 1 )); then
  for file in $prefix/**/*(.); do
    [[ $(file -b $file) == Mach-O* ]] || continue
    relative=${file#$prefix/}
    lipo -create $work/${^architectures}/install/$relative -output $file
  done
fi
