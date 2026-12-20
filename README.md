# Nimb

A native macOS GUI for [Neovim](https://neovim.io), written in Swift and drawn with Metal.

[![Release](https://img.shields.io/github/v/release/foxacid7cd/Nimb)](https://github.com/foxacid7cd/Nimb/releases/latest)
[![Build](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml/badge.svg)](https://github.com/foxacid7cd/Nimb/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15.6+](https://img.shields.io/badge/macOS-15.6%2B-black?logo=apple)
![Neovim 0.13](https://img.shields.io/badge/Neovim-0.13-57A143?logo=neovim&logoColor=white)

![Nimb editing a Lua file, with its tab bar showing open buffers and tab pages](.github/screenshot.png)

Nimb embeds Neovim and draws its UI natively: every Neovim window is a grid of
its own, rendered on the GPU, with a real macOS tab bar, menus and windows
around it. Your configuration and plugins work as they do in a terminal. Nimb
ships its own Neovim, so there is nothing else to install.

## Features

**Rendering**

- Metal renderer, with Core Graphics as a fallback
- Smooth, pixel-precise scrolling with trackpad momentum, and scrollbars
- Box-drawing, block and Powerline characters drawn to fill their cells, so lines join without gaps
- Undercurl, double, dotted and dashed underlines, and strikethrough

**Neovim**

- Multigrid UI: windows and floating windows are separate grids, so they scroll and redraw on their own
- A native tab bar for buffers and tab pages, with the current mode
- `'guifont'` and `'linespace'`; `:set guifont=*` opens the font panel
- `:restart` and `:connect` keep the same window
- Nimb is the clipboard provider, so yanks reach the macOS pasteboard
- `vim.notify` messages become macOS notifications while Nimb is in the background
- `:checkhealth nimb-gui`

**macOS**

- Open, Open Recent, Save, Save As, Undo, Cut, Copy, Paste and Select All menus that act on Neovim
- ⌘ shortcuts no menu uses reach Neovim as `<D-…>` mappings
- Option as Meta, for the left, right or both Option keys
- Normal-mode commands keep working on non-English keyboard layouts, through `'langmap'`
- ⌘-click URLs and file paths, including `path:line:column`, in any buffer, terminals included
- Drop files on a window to open them there, or drop text to paste it
- Several windows, each with its own Neovim
- Neovim starts with your login shell's environment, so `PATH` matches your terminal's

## Installation

Download `Nimb-<version>-universal.zip` from the
[latest release](https://github.com/foxacid7cd/Nimb/releases/latest), unzip it
and move `Nimb.app` to `/Applications`. It runs on Apple silicon and Intel
Macs with macOS 15.6 or later.

Nimb is not notarized yet, so macOS blocks it the first time you open it:

1. Open Nimb, and when macOS says it could not verify it, click **Done**.
2. Open **System Settings → Privacy & Security**, click **Open Anyway** next to
   the message about Nimb, and confirm.

Or clear the quarantine flag in a terminal instead:

```sh
xattr -dr com.apple.quarantine /Applications/Nimb.app
```

### Building from source

You need a Mac with Apple silicon and macOS Tahoe 26.6 or later, for
[Xcode 27](https://developer.apple.com/xcode/), and [Homebrew](https://brew.sh).
Xcode 27 does not run on Intel Macs, but builds for them: see below.

```sh
brew install mise cmake ninja gettext
git clone --recursive https://github.com/foxacid7cd/Nimb.git
cd Nimb
make install
```

`make install` builds Neovim from the submodule (the longest step, only the
first time), generates the Swift API bindings, builds a Release app for your
Mac and copies it to `/Applications`.
[mise](https://mise.jdx.dev) provides the pinned versions of Tuist and SwiftFormat.

`make install` builds for the Mac it runs on. `make archive
ARCHITECTURES="arm64 x86_64"` builds a universal zip into `.build/export`
instead, as releases are; the Intel half of Neovim's build needs
[Rosetta](https://support.apple.com/102527).

The app is signed ad hoc, so macOS asks again for permissions such as file
access after each rebuild. With a code signing certificate named
`Nimb Local Signing` in your keychain, `make install` signs with it instead
and the permissions stay.

## Usage

### From a terminal

Install the `nimb` command from **Settings → General → Command Line**. It links
`/usr/local/bin/nimb` to the copy inside the app.

```sh
nimb notes.md               # open a file
nimb src/main.c:42:7        # at a line and column
nimb ~/Projects/app         # open a folder and make it the working directory
git log -p | nimb -         # read stdin into a new buffer
export EDITOR="nimb --wait" # return only once the file is closed
```

### In your configuration

Nimb sets `vim.g.nimb` before your configuration runs:

```lua
if vim.g.nimb then
  vim.o.guifont = "JetBrains Mono:h14"
  vim.o.linespace = 2
end
```

| Command | Description |
| --- | --- |
| `:NimbSettings [general\|startup\|advanced]` | Open the Settings window |
| `:NimbNewWindow` | Open another window with its own Neovim |
| `:checkhealth nimb-gui` | Show how Nimb is attached and what it provides |

**Settings → Startup** chooses which configuration Neovim loads (yours,
`-u NORC`, `-u NONE` or a file of your choice) and sets extra environment
variables.

## Development

```sh
make neovim     # build Neovim into .build/package
make generate   # generate the Xcode workspace and the Neovim API bindings
open Nimb.xcworkspace
```

The workspace is generated by [Tuist](https://tuist.dev) from `Project.swift`;
run `mise exec -- tuist generate` again after adding or removing files.

| Path | Contents |
| --- | --- |
| `Nimb/` | The app: windows, views, menus and settings |
| `Sources/NimbCore` | MessagePack, RPC and shared utilities |
| `Sources/NimbNeovim` | The Neovim process and the generated API bindings |
| `Sources/NimbState` | UI state and the reducer that applies Neovim's redraw events |
| `Sources/NimbRendering` | Metal scene building, glyph atlas and renderer |
| `Sources/NimbMacros` | Swift macros used across the modules |
| `NeovimRuntime/` | `nimb-gui`, the Lua side, sent to Neovim on attach |
| `generate/` | The generator of the API bindings from `nvim --api-info` |
| `Third-Party/neovim` | Neovim, as a submodule |

### Tests

```sh
xcodebuild test -workspace Nimb.xcworkspace -scheme Nimb -destination 'platform=macOS'
make test-lua   # only the nimb-gui specs
```

The suite covers RPC, the reducer, grid layout and Metal scene building, with
seeded randomized tests
that compare incremental updates against state rebuilt from scratch. It also
runs integration tests against the Neovim from `make neovim`, the `nimb-gui`
Lua specs and golden files for the code generator. CI runs it on every push to
`main` and on pull requests.

### Contributing

Issues and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers
reporting bugs, the conventions the code follows and how releases are made.
Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

Nimb is available under the [MIT License](LICENSE). It bundles Neovim, which
is distributed under the [Apache 2.0 and Vim licenses](https://github.com/neovim/neovim/blob/master/LICENSE.txt).
