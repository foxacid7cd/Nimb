<div align="center">

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/logo-dark.svg">
    <img src=".github/logo-light.svg" width="280" alt="Nimb">
  </picture>
</h1>

Neovim GUI for macOS

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)

</div>

Nimb ships with Neovim 0.13 and loads your existing config and plugins.

![Nimb with two Lua files side by side](.github/screenshot.png)

Trackpad scrolling works pixel by pixel, including in floating windows. Nimb
uses the macOS find pasteboard, so ⌘G can repeat a search you started in Safari.

## Install

Nimb runs on macOS 15.6 or later on Apple silicon and Intel Macs. Download the
zip from the [latest release](https://github.com/foxacid7cd/Nimb/releases/latest),
unzip it, and move Nimb.app to Applications.

Nimb isn't notarized yet, so macOS will block the first launch. Click
**Open Anyway** in System Settings → Privacy & Security, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Nimb.app
```

Release builds update through Sparkle.

## Configuration

Use `vim.g.nimb` for GUI-only settings in your Neovim config.

```lua
if vim.g.nimb then
  vim.o.guifont = "MesloLGS Nerd Font:h13"
end
```

![The cursor jumping between two windows](.github/cursor.gif)

*Rainbow cursor trail*

## Command line

In Settings → General, click **Install** next to **nimb command**.

```sh
nimb src/main.c:42
export EDITOR="nimb --wait"
```

`nimb --help` lists the other options.

Run `:checkhealth nimb-gui` in Nimb for diagnostics.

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
