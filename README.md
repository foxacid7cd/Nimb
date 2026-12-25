<div align="center">

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/logo-dark.svg">
    <img src=".github/logo-light.svg" width="280" alt="Nimb">
  </picture>
</h1>

Neovim GUI for macOS

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15.6+](https://img.shields.io/badge/macOS-15.6%2B-black?logo=apple)
![Neovim 0.13](https://img.shields.io/badge/Neovim-0.13-57A143?logo=neovim&logoColor=white)

</div>

Nimb runs the bundled Neovim 0.13 with your existing config and plugins.
It uses native macOS tabs and menus and renders text with Metal.

![Nimb with two Lua files side by side](.github/screenshot.png)

Trackpad scrolling moves by pixels, including in Neovim's floating windows.
The cursor glides into place, with several trails to choose from. The GIF shows
Rainbow. You can turn off cursor animation and font ligatures in
**Settings → Appearance**.

⌘C and ⌘V use the system clipboard. ⌘-click a link or file path to open it.
Each Nimb window runs its own Neovim process by default.

![The cursor jumping between two windows with the Rainbow trail](.github/cursor.gif)

## Install

Download the zip from the [latest release](https://github.com/foxacid7cd/Nimb/releases/latest),
unzip it, and move `Nimb.app` to `/Applications`. Nimb runs on Apple silicon and
Intel Macs with macOS 15.6 or later.

Nimb isn't notarized yet. If macOS blocks the first launch, click **Open Anyway**
in **System Settings → Privacy & Security**. You can also clear the quarantine
flag in Terminal.

```sh
xattr -dr com.apple.quarantine /Applications/Nimb.app
```

Release builds get updates through Sparkle.

## Usage

Use `vim.g.nimb` in your Neovim config to set options only when running in Nimb.

```lua
if vim.g.nimb then
  vim.o.guifont = "MesloLGS Nerd Font:h13"
end
```

To get the `nimb` command, open **Settings → General** and click **Install**
next to **nimb command**.

```sh
nimb src/main.c:42
nimb -d old.c new.c
nimb --new-window
export EDITOR="nimb --wait"
```

`nimb --help` lists the other options.

Run `:checkhealth nimb-gui` in Nimb for diagnostics.

## Building

Building Nimb requires an Apple silicon Mac with
[Xcode 27](https://developer.apple.com/xcode/) and [Homebrew](https://brew.sh).

```sh
brew install mise cmake ninja gettext
git clone --recursive https://github.com/foxacid7cd/Nimb.git
cd Nimb
make install
```

`make install` puts `Nimb.app` in `/Applications`. The first build takes a few
minutes because it also compiles Neovim. See [CONTRIBUTING.md](CONTRIBUTING.md)
for the development setup.

## License

Nimb is licensed under the [MIT License](LICENSE). The bundled Neovim is under the
[Apache 2.0 and Vim licenses](https://github.com/neovim/neovim/blob/master/LICENSE.txt).
