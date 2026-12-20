# Nimb

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)
[![Build](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml/badge.svg)](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15.6+](https://img.shields.io/badge/macOS-15.6%2B-black?logo=apple)
![Neovim 0.13](https://img.shields.io/badge/Neovim-0.13-57A143?logo=neovim&logoColor=white)

Nimb is a Neovim GUI for macOS. It runs Neovim with your own config and
plugins, and draws it with Metal in an ordinary Mac window, with a native tab
bar and menus.

![Nimb editing a Lua file](.github/screenshot.png)

Each Neovim window and float is drawn as a grid of its own, so scrolling is
smooth and follows the trackpad to the pixel. The usual Mac shortcuts work, ⌘C
and ⌘V use the system clipboard, ⌘-click opens links and file paths, and every
window runs its own Neovim. Neovim 0.13 comes bundled.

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
