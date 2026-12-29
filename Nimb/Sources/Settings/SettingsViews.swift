// SPDX-License-Identifier: MIT

import NimbRendering
import NimbState
import SwiftUI

private let formWidth: CGFloat = 500

struct SettingsGeneralView: View {
  @Bindable var model: SettingsModel

  private var commandStatusDescription: String {
    switch model.commandStatus {
    case .installed: "Installed in \(CommandLineTool.directory)"
    case .notInstalled: "Not installed"
    case .linkedElsewhere: "Links to another copy of Nimb"
    case .occupied: "\(CommandLineTool.destination) belongs to another program"
    }
  }

  var body: some View {
    Form {
      Section("Keyboard") {
        Picker(selection: $model.optionAsMeta) {
          ForEach(OptionAsMeta.allCases, id: \.self) { Text($0.title) }
        } label: {
          Text("Option key as Meta")
          Text("Sends <M-…> chords instead of the characters it types.")
        }
        Toggle(isOn: $model.mapsLayoutToASCII) {
          Text("Commands use the English layout")
          Text("On any layout, Normal, Visual and Operator-pending keys act as on the English one, unless your config sets 'langmap'. Typed text stays as it is.")
        }
      }

      Section("Scrolling") {
        LabeledContent {
          HStack {
            Slider(value: $model.scrollSpeed, in: 0.5 ... 3, step: 0.25)
              .frame(width: 160)
            Text(model.scrollSpeed.formatted(.number.precision(.fractionLength(0 ... 2))) + "×")
              .monospacedDigit()
              .frame(width: 44, alignment: .trailing)
          }
        } label: {
          Text("Speed")
          Text("At 1×, text follows your fingers.")
        }
        Toggle("Smooth scrolling", isOn: $model.isSmoothScrollingEnabled)
      }

      Section("Window") {
        Toggle(isOn: $model.keepsNeovimRunningWhenWindowCloses) {
          Text("Keep Neovim running when the last window closes")
          Text("Click the Dock icon to bring the window back as it was. Closing any other window quits its Neovim.")
        }
      }

      Section {
        LabeledContent {
          switch model.commandStatus {
          case .installed:
            Button("Uninstall", action: model.uninstallCommand)
          case .linkedElsewhere,
               .notInstalled:
            Button("Install", action: model.installCommand)
          case .occupied:
            EmptyView()
          }
        } label: {
          Text("\(CommandLineTool.name) command")
          Text(commandStatusDescription)
        }
      } header: {
        Text("Terminal")
      } footer: {
        footnote(
          "Opens files and folders: \(CommandLineTool.name) [path[:line[:column]] …]. Use \(CommandLineTool.name) --wait as $EDITOR, and \(CommandLineTool.name) - to read stdin.",
        )
      }
    }
    .settingsFormStyle()
    .onAppear(perform: model.refreshCommandStatus)
  }
}

struct SettingsAppearanceView: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section {
        Picker(selection: $model.appAppearance) {
          ForEach(AppAppearance.allCases, id: \.self) { Text($0.title) }
        } label: {
          Text("Appearance")
          Text("Sets 'background' in Neovim, unless your config does. The colorscheme has to support both.")
        }
      }

      Section {
        LabeledContent {
          HStack {
            Button("Reset", action: model.resetFont)
            Button("Choose…", action: model.chooseFont)
          }
        } label: {
          Text("Font")
          Text(model.fontDescription)
        }
        Toggle(isOn: $model.isLigaturesEnabled) {
          Text("Ligatures")
          Text("Combine sequences such as -> and !=, if the font can.")
        }
        Picker(selection: $model.thinStrokes) {
          ForEach(ThinStrokes.allCases, id: \.self) { Text($0.title) }
        } label: {
          Text("Thin strokes")
          Text("Leaves out the weight macOS adds to text when it smooths it.")
        }
      } header: {
        Text("Text")
      } footer: {
        footnote("The font is for this session. To keep it, set 'guifont' in your config.")
      }

      Section("Cursor") {
        Toggle(isOn: $model.isCursorAnimationEnabled) {
          Text("Animated cursor")
          Text("Stays still while Reduce motion is on in Accessibility settings.")
        }
        Picker(selection: $model.cursorShader) {
          ForEach(CursorShader.allCases, id: \.self) { shader in
            Text(shader.title)
          }
        } label: {
          Text("Cursor shader")
          Text(model.cursorShader.summary)
        }
        .disabled(!model.isCursorAnimationEnabled)
      }

      Section("Floating Windows") {
        Toggle(isOn: $model.isFloatingWindowEffectsEnabled) {
          Text("Frosted floating windows")
          Text("Blur what is behind them, and fade in and out.")
        }
        Toggle(isOn: $model.isCommandLineFloating) {
          Text("Floating command line")
          Text("Shows it near the top of the window and messages in a corner, instead of in the last row. Plugins such as noice.nvim keep drawing their own.")
        }
        Picker("Messages", selection: $model.messagesCorner) {
          ForEach(MessagesCorner.allCases, id: \.self) { corner in
            Text(corner.title)
          }
        }
        .disabled(!model.isCommandLineFloating)
      }
    }
    .settingsFormStyle()
  }
}

struct SettingsStartupView: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section {
        Picker("Configuration", selection: .init(get: { model.vimrcChoice }, set: model.selectVimrc)) {
          Text("Default").tag(SettingsModel.VimrcChoice.standard)
          Text("Skip user config (NORC)").tag(SettingsModel.VimrcChoice.norc)
          Text("Skip config and plugins (NONE)").tag(SettingsModel.VimrcChoice.none)
          Divider()
          Text("Custom File").tag(SettingsModel.VimrcChoice.custom)
        }
        if let path = model.customVimrcPath {
          LabeledContent {
            Button("Choose…", action: model.chooseVimrcFile)
          } label: {
            Text("File")
            Text(path)
              .lineLimit(1)
              .truncationMode(.middle)
              .help(path)
          }
        }
      } header: {
        Text("Neovim")
      } footer: {
        footnote("Takes effect the next time Nimb starts.")
      }

      Section {
        ForEach(model.environment) { variable in
          HStack {
            TextField("Name", text: model.binding(\.name, of: variable), prompt: Text("NAME"))
              .labelsHidden()
              .font(.body.monospaced())
              .frame(width: 200)
            TextField("Value", text: model.binding(\.value, of: variable), prompt: Text("value"))
              .labelsHidden()
              .font(.body.monospaced())
            Button {
              model.removeEnvironmentVariable(id: variable.id)
            } label: {
              Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove")
          }
        }
        Button("Add Variable", systemImage: "plus", action: model.addEnvironmentVariable)
          .buttonStyle(.borderless)
      } header: {
        Text("Environment Variables")
      } footer: {
        if model.duplicateEnvironmentNames.isEmpty {
          footnote("Passed to the login shell that sets up Neovim's environment; shell startup files can override them.")
        } else {
          footnote("Defined more than once: \(model.duplicateEnvironmentNames.sorted().joined(separator: ", ")). The last one wins.")
            .foregroundStyle(.red)
        }
      }
    }
    .settingsFormStyle()
  }
}

struct SettingsAdvancedView: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section {
        Picker("Renderer", selection: model.debugBinding(\.isCoreGraphicsRenderingEnabled) {
          Actions.ToggleCoreGraphicsRendering()
        }) {
          Text("Metal").tag(false)
          Text("Core Graphics").tag(true)
        }
      } header: {
        Text("Rendering")
      } footer: {
        footnote("Metal is recommended. Core Graphics helps tell rendering bugs apart.")
      }

      Section("Diagnostics") {
        Toggle(isOn: model.debugBinding(\.isFrameStatsLoggingEnabled) {
          Actions.ToggleFrameStatsLogging()
        }) {
          Text("Log rendering performance")
          Text("Writes frame timings to the system log. Console shows them.")
        }
      }
    }
    .settingsFormStyle()
  }
}

private extension SettingsModel {
  /// By id, not index as ForEach's own: a text field still reads its binding
  /// after its variable is removed.
  func binding(
    _ keyPath: WritableKeyPath<EnvironmentVariable, String>,
    of variable: EnvironmentVariable,
  )
    -> Binding<String>
  {
    .init(
      get: { (self.environment.first { $0.id == variable.id } ?? variable)[keyPath: keyPath] },
      set: { value in
        if let index = self.environment.firstIndex(where: { $0.id == variable.id }) {
          self.environment[index][keyPath: keyPath] = value
        }
      },
    )
  }

  func debugBinding(
    _ keyPath: KeyPath<NimbState.State.Debug, Bool>,
    toggle: @escaping () -> any Action,
  )
    -> Binding<Bool>
  {
    .init(
      get: { self.debug[keyPath: keyPath] },
      set: { isOn in
        if isOn != self.debug[keyPath: keyPath] {
          self.dispatch(toggle())
        }
      },
    )
  }
}

private extension CursorShader {
  var title: String {
    switch self {
    case .glide: "Glide"
    case .warp: "Warp"
    case .comet: "Comet"
    case .blaze: "Blaze"
    case .rainbow: "Rainbow"
    }
  }

  var summary: String {
    switch self {
    case .glide: "The whole trail fades."
    case .warp: "The trail is a solid smear."
    case .comet: "The cursor and its trail glow."
    case .blaze: "The trail has an outline."
    case .rainbow: "The trail has the colours of a rainbow."
    }
  }
}

private func footnote(_ text: String) -> some View {
  Text(text)
    .font(.footnote)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
}

private extension View {
  func settingsFormStyle() -> some View {
    formStyle(.grouped)
      .scrollDisabled(true)
      .frame(width: formWidth)
      .fixedSize(horizontal: false, vertical: true)
  }
}
