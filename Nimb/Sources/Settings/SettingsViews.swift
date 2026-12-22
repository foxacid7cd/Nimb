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
        Picker("Option key as Meta", selection: $model.optionAsMeta) {
          ForEach(OptionAsMeta.allCases, id: \.self) { Text($0.title) }
        }
        Toggle("Commands use the English layout", isOn: $model.mapsLayoutToASCII)
        LabeledContent("Scroll speed") {
          HStack {
            Slider(value: $model.scrollSpeed, in: 0.5 ... 3, step: 0.25)
            Text(model.scrollSpeed.formatted(.number.precision(.fractionLength(0 ... 2))) + "×")
              .monospacedDigit()
              .frame(width: 44, alignment: .trailing)
          }
        }
        Toggle("Smooth scrolling", isOn: $model.isSmoothScrollingEnabled)
        Toggle("Frosted floating windows", isOn: $model.isFloatingWindowEffectsEnabled)
        Toggle("Floating command line", isOn: $model.isCommandLineFloating)
        Toggle("Ligatures", isOn: $model.isLigaturesEnabled)
        Toggle("Animated cursor", isOn: $model.isCursorAnimationEnabled)
        Picker("Cursor shader", selection: $model.cursorShader) {
          ForEach(CursorShader.allCases, id: \.self) { shader in
            Text(shader.title)
          }
        }
        .disabled(!model.isCursorAnimationEnabled)
      } header: {
        Text("Editor")
      } footer: {
        footnote(
          "The font sets 'guifont' for this session; set it in your config to keep it. Ligatures controls whether the font combines sequences like -> or !=. An Option key acting as Meta sends <M-…> chords instead of the characters it types on your layout. On another layout, keys in Normal, Visual and Operator-pending mode act as on your English one through 'langmap', unless your config sets its own; typed text and the command line stay as typed. Ctrl, Command and Meta chords always use the English layout. At a scroll speed of 1×, text follows your fingers on the trackpad. Glide fades the cursor's whole trail, Warp makes it a solid smear, Comet adds a glow around the cursor and its trail, Blaze outlines it and Rainbow colours it. The cursor glides only while Reduce motion is off in Accessibility settings. Frosted floating windows blur what is behind them and fade in and out; off, they are opaque and show at once. Floating command line shows it near the top of the window instead of in the last row, unless noice.nvim is there to draw it.",
        )
      }

      Section {
        Toggle("Keep Neovim running when the last window closes", isOn: $model.keepsNeovimRunningWhenWindowCloses)
      } header: {
        Text("Window")
      } footer: {
        footnote("Closing the last window then hides it with every buffer, terminal and undo history intact; click the Dock icon to bring it back. Closing any other window quits its Neovim.")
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
        Text("Command Line")
      } footer: {
        footnote(
          "Opens files and folders from a terminal: \(CommandLineTool.name) [path[:line[:column]] …]. Use \(CommandLineTool.name) --wait as $EDITOR, and \(CommandLineTool.name) - to read stdin.",
        )
      }
    }
    .settingsFormStyle()
    .onAppear(perform: model.refreshCommandStatus)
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
        ForEach($model.environment) { $variable in
          HStack {
            TextField("Name", text: $variable.name, prompt: Text("NAME"))
              .labelsHidden()
              .font(.body.monospaced())
              .frame(width: 200)
            TextField("Value", text: $variable.value, prompt: Text("value"))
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

      Section {
        Toggle("Log Neovim UI events", isOn: model.debugBinding(\.isUIEventsLoggingEnabled) {
          Actions.ToggleDebugUIEventsLogging()
        })
        Toggle("Capture MessagePack traffic", isOn: model.debugBinding(\.isMessagePackInspectorEnabled) {
          Actions.ToggleDebugMessagePackInspector()
        })
        Toggle("Log state actions", isOn: model.debugBinding(\.isStoreActionsLoggingEnabled) {
          Actions.ToggleStoreActionsLogging()
        })
        Toggle("Verify state updates", isOn: model.debugBinding(\.isUpdatesVerificationEnabled) {
          Actions.ToggleUpdatesVerification()
        })
        Toggle("Log rendering performance", isOn: model.debugBinding(\.isFrameStatsLoggingEnabled) {
          Actions.ToggleFrameStatsLogging()
        })
        Toggle("Reduce state on main thread", isOn: model.debugBinding(\.isReducingOnMainThreadEnabled) {
          Actions.ToggleReducingOnMainThread()
        })
      } header: {
        Text("Diagnostics")
      } footer: {
        footnote("Reducing state on the main thread takes effect the next time Nimb starts.")
      }
    }
    .settingsFormStyle()
  }
}

private extension SettingsModel {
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
