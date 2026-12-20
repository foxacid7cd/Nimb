# Contributing to Nimb

Bug reports, ideas and pull requests are all welcome.

## Reporting a bug

Open an issue with the bug report form. It asks for the Nimb and macOS versions
and the output of `:checkhealth nimb-gui`.

Check whether the bug happens without your configuration too: set **Settings →
Startup → Configuration** to **Skip config and plugins (NONE)**. A bug that
also happens in Neovim in a terminal belongs to
[Neovim](https://github.com/neovim/neovim/issues).

## Setting up

Install what [Building from source](README.md#building-from-source) lists, then:

```sh
git clone --recursive https://github.com/foxacid7cd/Nimb.git
cd Nimb
make neovim     # build Neovim into .build/package
make generate   # generate the Xcode workspace and the Neovim API bindings
open Nimb.xcworkspace
```

Run `mise exec -- tuist generate` after adding or removing files. Debug builds
have a bundle identifier, settings and icon of their own, and install their
command as `nimb-debug`, so they run beside an installed Nimb.

## Making a change

- Keep a pull request to one change. Write commit messages as an imperative
  sentence, such as "Redraw the tabline when the buffer list changes".
- Add a test with a bug fix, one that fails without the fix. Swift tests live in
  `Nimb/Tests/Unit`, the specs of the Lua side in `NeovimRuntime/test`.
- Run `make format` before committing. `.mise.toml` pins the SwiftFormat
  version.
- Use comments sparingly: a line or two on what code does and why, where the
  code cannot say it itself.
- Try changes in Debug builds. To drive Nimb, use a custom vimrc (**Settings →
  Startup**), not the Accessibility API.

## Running the tests

```sh
xcodebuild test -workspace Nimb.xcworkspace -scheme Nimb -destination 'platform=macOS'
make test-lua
```

The integration tests start the Neovim from `make neovim`. After an intended
change to the API binding generator, rerecord its golden files:

```sh
TEST_RUNNER_NIMB_RECORD_GOLDEN=1 xcodebuild test -workspace Nimb.xcworkspace \
  -scheme Nimb -destination 'platform=macOS' -only-testing:NimbTests/GeneratorTests
```

## Releasing

1. Set `MARKETING_VERSION` in `Project.swift` to the new version, and move the
   Unreleased entries of `CHANGELOG.md` under a heading for it.
2. Commit, then tag and push: `git tag v0.2.0 && git push origin v0.2.0`.

The Release workflow checks the tag against `Project.swift`, builds the app and
publishes the release, with the changelog entry as its notes. `make archive`
builds the same zip locally, into `.build/export`.

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
