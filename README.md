<div align="center">

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/logo-dark.svg">
    <img src=".github/logo-light.svg" width="280" alt="Nimb">
  </picture>
</h1>

A Neovim GUI for macOS, drawn with Metal

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)
[![Build](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml/badge.svg)](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15.6+](https://img.shields.io/badge/macOS-15.6%2B-black?logo=apple)
![Neovim 0.13](https://img.shields.io/badge/Neovim-0.13-57A143?logo=neovim&logoColor=white)

</div>

Nimb runs Neovim with your own config and plugins in an ordinary Mac window,
with native tabs and menus. Neovim 0.13 comes bundled.

![Nimb with two Lua files side by side](.github/screenshot.png)

- **Smooth scrolling** that follows the trackpad to the pixel, in every Neovim
  window and float.
- **Animated cursor** that glides to where it moves, with a choice of trails.
- **Font ligatures**, which you can turn off in Settings.
- **Mac shortcuts**: ⌘C and ⌘V use the system clipboard, and ⌘-click opens links
  and file paths.
- **Several windows**, each running its own Neovim.

![The cursor jumping between two windows with the Rainbow trail](.github/cursor.gif)

## Install

Download the zip from the [latest release](https://github.com/foxacid7cd/Nimb/releases/latest),
unzip it and move Nimb.app to Applications. It runs on Apple silicon and Intel
Macs with macOS 15.6 or later.

Nimb isn't notarized yet, so macOS refuses to open it the first time. Allow it
with **Open Anyway** in System Settings → Privacy & Security, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Nimb.app
```

Releases after 0.1.1 update themselves through Sparkle. Builds from source don't.

## Usage

Nimb loads your usual Neovim config. Settings meant only for the GUI can check
`vim.g.nimb`:

```lua
if vim.g.nimb then
  vim.o.guifont = "JetBrains Mono:h14"
end
```

Settings → General installs a `nimb` command for the terminal:

```sh
nimb src/main.c:42
export EDITOR="nimb --wait"
```

If something doesn't behave, `:checkhealth nimb-gui` shows how Nimb is set up.

## Building

You need an Apple silicon Mac with [Xcode 27](https://developer.apple.com/xcode/)
and [Homebrew](https://brew.sh):

```sh
brew install mise cmake ninja gettext
git clone --recursive https://github.com/foxacid7cd/Nimb.git
cd Nimb
make install
```

This builds Neovim and the app, and copies Nimb.app to /Applications. The first
build takes a few minutes, mostly for Neovim. [CONTRIBUTING.md](CONTRIBUTING.md)
covers working on the code.

## License

[MIT](LICENSE). The bundled Neovim is under the
[Apache 2.0 and Vim licenses](https://github.com/neovim/neovim/blob/master/LICENSE.txt).
