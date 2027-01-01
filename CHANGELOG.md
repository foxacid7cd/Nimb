# Changelog

Notable changes to Nimb. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.12.3] - 2027-01-01

### Changed

- The line that `'cursorline'` highlights glides up and down together with the animated
  cursor.

### Fixed

- The line that `'cursorline'` highlights no longer multiplies during smooth scrolling. It
  stays in place while the text scrolls past, or moves along with its text.
- The cursor stays still when it keeps its place on screen during smooth scrolling. It
  used to sway.
- A question such as "Save changes?" no longer blinks when you scroll or press a key that
  is not one of its answers.

## [0.12.2] - 2026-12-30

### Fixed

- The outline of the cursor in an inactive window is one point thick with Metal, as with
  Core Graphics. It was half that on Retina displays.

## [0.12.1] - 2026-12-30

### Fixed

- Underlines, undercurls, strikethroughs and overlines are one point thick with both
  renderers. On Retina displays they were half that: always with Metal, and since 0.12.0
  with Core Graphics too.

## [0.12.0] - 2026-12-30

### Added

- **Settings → Appearance → Thin strokes** draws text without the weight macOS adds to
  it when it smooths it: always, on Retina displays, on dark backgrounds, or only where
  both are true. The same choices as in iTerm2. Off by default.

### Changed

- Cells are a whole number of the display's pixels wide, so letters are evenly spaced.
  With some fonts, a window fits slightly more or fewer columns than before.

### Fixed

- The Core Graphics renderer draws underlines, strikethroughs and overlines as thin as
  Metal does. They were twice as thick on Retina displays.
- With the Core Graphics renderer, lines drawn after a dashed or dotted underline are no
  longer dashed too.
- Undercurls are an unbroken line with Metal, instead of separate dots.

## [0.11.2] - 2026-12-28

### Fixed

- `:terminal` and `:!` run your login shell instead of `sh`. Neovim started without
  `SHELL`, and also without `USER`, `TMPDIR` and `SSH_AUTH_SOCK`, so `git` and `ssh`
  could not reach the SSH agent.

## [0.11.1] - 2026-12-28

### Changed

- Text starts right below the title bar again, without the small gap 0.11.0 added.

## [0.11.0] - 2026-12-27

### Changed

- The title bar has the background of the colorscheme and shows the current file
  in its middle, with the folder. Click it for the open buffers, drag its icon to
  drag the file, Command-click it for the path.
- Tab pages show by name in a row of their own below the title bar, once there is
  more than one. Drag them to reorder; the close button or a middle click closes
  them. They were numbers in the title bar.
- A window opens in the background the colorscheme had last time, instead of
  changing colour once Neovim has read its config.
- Text keeps a small distance from the title bar.
- **Floating command line** is on unless you turned it off: the command line shows
  near the top of the window and messages in a corner, instead of in the last row.
- The floating command line, its completions and messages show on frosted panels in
  the colorscheme's colors. They are solid with Reduce transparency on or
  "Frosted floating windows" off.
- Completions list inside the command line's panel, with their number.
- Each message has a card of its own, with an icon for warnings and errors. Output
  too long for one says how many lines are left and has a button for `g<`.
- Questions such as those of `:confirm` have a button for every answer. The keys
  work as before.

## [0.10.0] - 2026-12-27

### Added

- Dim, blinking, concealed and overlined text, which programs in `:terminal` use
  and highlights can set. Blinking text is steady with Reduce motion on.
- `:connect` reaches servers over TCP, such as `:connect 192.168.1.5:6666`.
- `mousefocus` makes the window under the pointer the current one, and
  `nomousehide` keeps the pointer visible while typing.
- Windows opened with `external = true` in `nvim_open_win()` show as macOS
  windows of their own. They were invisible, though they could take the cursor.
  Each opens where you last left one of its filetype, with the size you gave it.
- Images shown with `vim.ui.img`.
- The menus of `:menu` show in the menu bar. Items that do nothing in the current
  mode are dimmed.
- The cursors of a multicursor session are drawn as cursors: in the shape of the
  main one, blinking with it, in the colours of `MCursor`. They were highlighted
  cells, whatever the mode.
- The cursor takes the second highlight in `guicursor`, such as `lCursor`, while
  `:lmap` mappings apply.

### Fixed

- A Neovim that failed to start could be reported without its exit status and
  what it had printed.
- `:restart` and `:connect` on a server reached with `:connect ssh://…` go through
  the same SSH tunnel. Neovim was not told the address Nimb had connected to.

## [0.9.3] - 2026-12-26

### Fixed

- Nimb kept everything it had drawn for a window or popup after it closed, so a
  long session took more and more memory and drew slower. A thousand closed
  popups held about 360 MB.
- `:restart` with unsaved changes left empty windows and an error. Nimb now
  stays as it was, with Neovim's message about the changes.
- A key pressed just as Neovim quit could end Nimb with all its windows.

## [0.9.2] - 2026-12-25

### Changed

- A trackpad swipe scrolls one way at a time, up and down or sideways, and
  follows the fingers when they turn. Diagonal swipes no longer jerk sideways
  in windows with `nowrap`.

### Fixed

- Scrolling while a command such as `r` or `f` waits for its key goes by the
  right distance. Steps after the first could scroll twice.
- A force click looks up whole words in Chinese and Japanese text, on either
  half of a character. It took one character at a time.
- ⌘⇧Space, and ⌥⇧Space with Option as Meta, reach Neovim with Shift, as
  `<D-S-Space>` and `<M-S-Space>`. Mappings for them never ran.
- `FocusGained` fires in a new window and after `:restart`. Neovim did not know
  the window had focus until you left it and came back.

## [0.9.1] - 2026-12-24

### Changed

- Taking in what Neovim redraws on a half-page scroll takes less than half the
  time it did.

### Fixed

- A window could keep showing old text or colors when the layout changed right
  after them, until Neovim next redrew it.

## [0.9.0] - 2026-12-24

### Added

- ⌘-click opens links that Neovim marks itself, such as `[text](url)` in Markdown,
  where the address is not in the text.
- A line below the title bar shows the progress of tasks that report it to
  Neovim, such as `vim.pack` updates, `:checkhealth` and slow reads and writes.
- The close button has the usual dot while a buffer has unsaved changes.
- **Edit → Find** with the usual shortcuts: ⌘F, ⌘G, ⇧⌘G and ⌘E. Searches go
  through the find pasteboard, so text searched for in Safari can be found in
  Nimb with ⌘G, and the other way around. ⌘F opens with it filled in. A shortcut
  the config maps, such as `<D-f>`, still runs that mapping.
- The Services menu gets the selected text, and a service can replace it. Folders
  in Finder have **New Nimb Window at Folder**.
- The search field in the Help menu finds Neovim's help.
- **File → Connect to Running Neovim** lists the servers to connect to, as
  `:connect` does.
- The `nimb` command takes `+command`, and `-d` to compare files side by side.
  `--new-window`, `--clean` and `-u` open a window whose Neovim has the
  environment and directory of the shell. So do the windows Nimb opens when the
  command launches it, as far as the environment goes.
- `guifontwide` sets the font of double-width characters, such as Chinese and
  Japanese.

### Changed

- `'background'` follows the light or dark appearance of macOS, as it follows the
  terminal's in a terminal. Neovim's own colors and colorschemes that have both
  change with it. Settings → Appearance can keep it light or dark, and setting
  `background` in the config turns this off.
- Dropping files types their paths at the cursor: quoted in a terminal, escaped in
  a command line. Hold ⌥ to open them in the window instead, as every drop did.
  A hint at the bottom of the window says so during the drag.

### Fixed

- A `nimb://` link on a web page could overwrite or delete a file, if opening Nimb
  from it was allowed. Such links can now do no more than open paths.

## [0.8.1] - 2026-12-24

### Fixed

- Trackpad scrolling that speeds up, slows down or turns around goes by the
  right distance. Every step used to go by the distance of the one before.

## [0.8.0] - 2026-12-24

### Added

- With **Floating command line** on, `:messages` and `g<` open in a window below
  the others, where they can be searched and copied from. `q` closes it.

### Changed

- **Floating command line** now covers messages too, through Neovim's
  `ext_messages`. They show in the lower right or left corner, as set in
  **Settings → Appearance**, for a few seconds, and output of several lines until
  the next key, so the "Press ENTER" prompt and the empty last row are gone. Keys
  typed so far, a macro being recorded and the ruler are in the title bar.
- It also steps aside for Neovim's own ui2, as it does for noice.nvim.
- Text in the floating command line keeps its colors.

### Fixed

- With **Floating command line** on, a question longer than half the window shows
  in the command line too. Page Up and Page Down scroll one that does not fit.
- The items of a right-click menu that reach past the window it opened in can be
  clicked.
- The cursor no longer flies to its first position while Neovim starts.

## [0.7.0] - 2026-12-23

### Added

- **About Nimb** has its own window, where the cursor writes out the logo. It also
  shows the version of the bundled Neovim.

### Changed

- Nimb has a new icon, which follows the dark, clear and tinted icon styles of
  macOS 26 and later.
- **File → Close Window** is now ⇧⌘W and closes the whole window with all its
  splits and tabs. ⌘W still closes the current split, and is called **Close**.

### Fixed

- With **Floating command line** on, a question such as "Save changes?" shows
  above its answers, instead of at the bottom of the window.
- In full screen the bar with the mode, buffers and tabs keeps its height. Its
  contents used to be drawn over the first lines of text.
- ⌘W in Settings closes Settings, not a split in the editor behind it.
- Underlines, undercurls and strikethroughs of a highlight without `guisp` take
  the color of its text. They used the default text color.
- ⌘-click opens a path or URL with wide characters in it, such as Japanese ones.
- The system dictionary lookup no longer gets a stray null character after each
  wide character, such as in Japanese text.

## [0.6.0] - 2026-12-23

### Added

- Jumps of a screen or more, such as `gg`, `G` or a distant search match, slide
  the last few rows into place out of a motion blur, showing which way the text
  went.
- Floating windows are frosted glass, and fade in and out as they open and
  close. **Settings → Frosted floating windows** turns this off; Reduce motion
  turns off the fades, and Reduce transparency the glass.
- **Settings → Floating command line** shows the command line near the top of the
  window, out of a short blur, with its completions below it, instead of in the
  last row. It is off unless you turn it on, and steps aside for noice.nvim.
- **Settings → Ligatures** turns off a font's ligatures, such as `->` or `!=`
  drawn as one glyph.
- Ligatures now cross highlight boundaries: adjacent text in one font is shaped
  together even when its colours differ.

### Changed

- The scrollbar is the system's own: it shows only while the text scrolls,
  widens under the pointer, and a click on its track follows **System Settings →
  Appearance**. Moving the cursor no longer brings it up.
- Settings has an Appearance tab for the font, the cursor and floating windows,
  and explains each setting under its name.
- The cursor's trail tapers from the cursor to a rounded tip and straightens as
  it lands, instead of ending as a slanted block.
- The cursor lands at once on a step of a cell or two, so it no longer lags
  behind the text as you type or delete, and other short moves are quicker.

### Removed

- The Debug menu. The renderer and logging of rendering performance are in
  **Settings → Advanced**; the other switches and dumping the application state
  are gone.

### Fixed

- A tabline the config draws, such as AstroNvim's, shows as it does in a
  terminal, so picking a buffer from it works.
- Scrolling and cursor animations move evenly: each frame is drawn for the
  moment it reaches the screen.
- `<C-b>` scrolls smoothly, as `<C-f>` does.
- Changing the font no longer jerks: the text, the grid's new size and the
  cursor change together in one frame.
- The cursor no longer trails behind the text when deleting one character at a
  time in fonts whose width is not a whole number of pixels.
- Dragging a split no longer stalls and jumps while the cursor is animated.
- Switching the renderer in **Settings → Advanced** redraws the window at once
  and without a flicker, instead of leaving it empty or out of date until the
  text changes.
- Removing the last environment variable in **Settings → Startup** no longer
  crashes Nimb.

## [0.4.0] - 2026-12-21

### Added

- **Settings → Cursor shader** chooses the cursor's rounded trail: Glide, Warp,
  Comet, Blaze or Rainbow. Comet adds a soft glow around the cursor and its trail.

## [0.3.0] - 2026-12-21

### Added

- The cursor glides to where it moves, with a trail that fades behind it.
  **Settings → Animated cursor** turns it off, and so does Reduce motion.

### Changed

- The title bar shows the current buffer; clicking it lists every buffer in a
  popover to filter by typing, switch to, or close one at a time.

### Fixed

- A cursor that moves mid-blink shows at once instead of staying hidden.
- The title bar names the current buffer in `:help` and other unlisted buffers.

## [0.2.0] - 2026-12-21

### Added

- Updates through Sparkle: release builds offer new versions as they come out,
  and **Check for Updates...** in the Nimb menu looks right away. This version
  has to be installed by hand once.

### Fixed

- UI events and event parameters that a newer Neovim adds, for instance after
  `:connect` to one, are skipped instead of ending the session.

## [0.1.1] - 2026-12-20

### Added

- Intel Macs: releases are universal binaries, Neovim included.

## [0.1.0] - 2026-12-20

The first release, for Apple Silicon Macs with macOS 15.6 or later. It bundles
Neovim 0.13.0.

### Added

- Metal rendering of Neovim's multigrid UI, with smooth, pixel-precise
  scrolling and a native tab bar for buffers and tab pages.
- `'guifont'` and `'linespace'`, the clipboard through the macOS pasteboard, and
  `vim.notify` messages as notifications while Nimb is in the background.
- File, Edit and View menus that act on Neovim, Option as Meta, and Normal-mode
  commands that keep working on non-English keyboard layouts.
- ⌘-click on URLs and file paths, drag and drop of files and text, and several
  windows, each with its own Neovim.
- The `nimb` command, which opens files at a line and column, reads stdin and
  waits for closed files as `$EDITOR`.
- `:NimbSettings`, `:NimbNewWindow` and `:checkhealth nimb-gui`.

[Unreleased]: https://github.com/foxacid7cd/Nimb/compare/v0.12.3...HEAD
[0.12.3]: https://github.com/foxacid7cd/Nimb/compare/v0.12.2...v0.12.3
[0.12.2]: https://github.com/foxacid7cd/Nimb/compare/v0.12.1...v0.12.2
[0.12.1]: https://github.com/foxacid7cd/Nimb/compare/v0.12.0...v0.12.1
[0.12.0]: https://github.com/foxacid7cd/Nimb/compare/v0.11.2...v0.12.0
[0.11.2]: https://github.com/foxacid7cd/Nimb/compare/v0.11.1...v0.11.2
[0.11.1]: https://github.com/foxacid7cd/Nimb/compare/v0.11.0...v0.11.1
[0.11.0]: https://github.com/foxacid7cd/Nimb/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/foxacid7cd/Nimb/compare/v0.9.3...v0.10.0
[0.9.3]: https://github.com/foxacid7cd/Nimb/compare/v0.9.2...v0.9.3
[0.9.2]: https://github.com/foxacid7cd/Nimb/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/foxacid7cd/Nimb/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/foxacid7cd/Nimb/compare/v0.8.1...v0.9.0
[0.8.1]: https://github.com/foxacid7cd/Nimb/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/foxacid7cd/Nimb/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/foxacid7cd/Nimb/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/foxacid7cd/Nimb/compare/v0.4.0...v0.6.0
[0.4.0]: https://github.com/foxacid7cd/Nimb/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/foxacid7cd/Nimb/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/foxacid7cd/Nimb/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/foxacid7cd/Nimb/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/foxacid7cd/Nimb/releases/tag/v0.1.0
