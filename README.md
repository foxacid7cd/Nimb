<div align="center">

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/logo-dark.svg">
    <img src=".github/logo-light.svg" width="280" alt="Nimb">
  </picture>
</h1>

Neovim GUI for macOS

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)
[![Build](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml/badge.svg)](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15.6+](https://img.shields.io/badge/macOS-15.6%2B-black?logo=apple)
![Neovim 0.13](https://img.shields.io/badge/Neovim-0.13-57A143?logo=neovim&logoColor=white)

</div>

Nimb is a Mac app for Neovim. It uses your existing config and plugins, but the
tabs and menus are native and the text is drawn with Metal. Neovim 0.13 is
inside the app, so there is nothing else to install.

![Nimb with two Lua files side by side](.github/screenshot.png)

Scrolling moves by pixels, not lines, and that includes floating windows. The
cursor is animated and has a few trail styles. The GIF below shows Rainbow. If
you don't like any of that, turn it off in Settings. Same for font ligatures.

⌘C and ⌘V work with the system clipboard, ⌘-click opens links and file paths.
Every window is a separate Neovim.

![The cursor jumping between two windows with the Rainbow trail](.github/cursor.gif)

## Install

Download the zip from the [latest release](https://github.com/foxacid7cd/Nimb/releases/latest),
unzip it and move Nimb.app to Applications. You need macOS 15.6 or later, Apple
silicon or Intel.

Nimb isn't notarized yet, so macOS will block the first launch. Click
**Open Anyway** in System Settings → Privacy & Security, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Nimb.app
```

After that it updates itself, unless you built it from source.

## Usage

For settings you only want in the GUI, check `vim.g.nimb`:

```lua
if vim.g.nimb then
  vim.o.guifont = "MesloLGS Nerd Font:h13"
end
```

You can install the `nimb` terminal command from Settings → General:

```sh
nimb src/main.c:42
nimb -d old.c new.c
nimb --new-window
export EDITOR="nimb --wait"
```

`nimb --help` lists the other options.

If something is broken, try `:checkhealth nimb-gui` first.

## Building

You need an Apple silicon Mac with [Xcode 27](https://developer.apple.com/xcode/)
and [Homebrew](https://brew.sh):

```sh
brew install mise cmake ninja gettext
git clone --recursive https://github.com/foxacid7cd/Nimb.git
cd Nimb
make install
```

This puts Nimb.app in /Applications. The first build takes a few minutes because
it compiles Neovim too. If you want to change the code, see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The bundled Neovim is under the
[Apache 2.0 and Vim licenses](https://github.com/neovim/neovim/blob/master/LICENSE.txt).
