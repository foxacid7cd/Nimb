// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import NimbRendering
import NimbState
import Observation

/// What the Settings views show and change: app state mirrored on each render,
/// and preferences read from and written to UserDefaults.
@Observable
final class SettingsModel {
  enum VimrcChoice: Hashable {
    case standard
    case norc
    case none
    case custom
  }

  struct EnvironmentVariable: Identifiable {
    let id = UUID()
    var name: String
    var value: String
  }

  private(set) var fontDescription = ""
  private(set) var debug = State.Debug()
  private(set) var vimrc = UserDefaults.standard.vimrc
  private(set) var commandStatus = CommandLineTool.status

  var optionAsMeta = UserDefaults.standard.optionAsMeta {
    didSet {
      UserDefaults.standard.optionAsMeta = optionAsMeta
    }
  }

  var mapsLayoutToASCII = KeyboardLayout.isMappingEnabled {
    didSet {
      KeyboardLayout.isMappingEnabled = mapsLayoutToASCII
    }
  }

  var scrollSpeed = UserDefaults.standard.scrollSpeed {
    didSet {
      UserDefaults.standard.scrollSpeed = scrollSpeed
    }
  }

  var isCursorAnimationEnabled = UserDefaults.standard.isCursorAnimationEnabled {
    didSet {
      UserDefaults.standard.isCursorAnimationEnabled = isCursorAnimationEnabled
    }
  }

  var cursorShader = UserDefaults.standard.cursorShader {
    didSet {
      UserDefaults.standard.cursorShader = cursorShader
    }
  }

  var isSmoothScrollingEnabled = UserDefaults.standard.isSmoothScrollingEnabled {
    didSet {
      UserDefaults.standard.isSmoothScrollingEnabled = isSmoothScrollingEnabled
    }
  }

  var isFloatingWindowEffectsEnabled = UserDefaults.standard.isFloatingWindowEffectsEnabled {
    didSet {
      UserDefaults.standard.isFloatingWindowEffectsEnabled = isFloatingWindowEffectsEnabled
    }
  }

  var appAppearance = UserDefaults.standard.appAppearance {
    didSet {
      UserDefaults.standard.appAppearance = appAppearance
      NSApplication.shared.appearance = appAppearance.appKit
    }
  }

  var isLigaturesEnabled = UserDefaults.standard.isLigaturesEnabled {
    didSet {
      UserDefaults.standard.isLigaturesEnabled = isLigaturesEnabled
      setLigaturesEnabled(isLigaturesEnabled)
    }
  }

  var isThinStrokesEnabled = UserDefaults.standard.isThinStrokesEnabled {
    didSet {
      UserDefaults.standard.isThinStrokesEnabled = isThinStrokesEnabled
      setThinStrokes(isThinStrokesEnabled)
    }
  }

  var isCommandLineFloating = UserDefaults.standard.isCommandLineFloating {
    didSet {
      UserDefaults.standard.isCommandLineFloating = isCommandLineFloating
      applyCommandLineSetting()
    }
  }

  var messagesCorner = UserDefaults.standard.messagesCorner {
    didSet {
      UserDefaults.standard.messagesCorner = messagesCorner
      setMessagesCorner(messagesCorner)
    }
  }

  var keepsNeovimRunningWhenWindowCloses = UserDefaults.standard.keepsNeovimRunningWhenWindowCloses {
    didSet {
      UserDefaults.standard.keepsNeovimRunningWhenWindowCloses = keepsNeovimRunningWhenWindowCloses
    }
  }

  var environment = UserDefaults.standard.environmentOverlay
    .sorted { $0.key < $1.key }
    .map { EnvironmentVariable(name: $0.key, value: $0.value) }
  {
    didSet {
      saveEnvironment()
    }
  }

  private(set) var duplicateEnvironmentNames = Set<String>()

  @ObservationIgnored private let store: Store
  @ObservationIgnored private let setLigaturesEnabled: (Bool) -> Void
  @ObservationIgnored private let setThinStrokes: (Bool) -> Void
  @ObservationIgnored private let applyCommandLineSetting: () -> Void
  @ObservationIgnored private let setMessagesCorner: (MessagesCorner) -> Void
  @ObservationIgnored private var font = Font()
  @ObservationIgnored private lazy var fontPanelTarget = FontPanelTarget(
    currentFont: { [weak self] in self?.font.appKit() },
    fontChanged: { [weak self] in self?.setGuifont($0) },
  )

  // MARK: Vimrc

  var vimrcChoice: VimrcChoice {
    switch vimrc {
    case .default: .standard
    case .norc: .norc
    case .none: .none
    case .custom: .custom
    }
  }

  var customVimrcPath: String? {
    guard case let .custom(url) = vimrc else {
      return nil
    }
    return (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
  }

  init(
    store: Store,
    setLigaturesEnabled: @escaping (Bool) -> Void,
    setThinStrokes: @escaping (Bool) -> Void,
    applyCommandLineSetting: @escaping () -> Void,
    setMessagesCorner: @escaping (MessagesCorner) -> Void,
  ) {
    self.store = store
    self.setLigaturesEnabled = setLigaturesEnabled
    self.setThinStrokes = setThinStrokes
    self.applyCommandLineSetting = applyCommandLineSetting
    self.setMessagesCorner = setMessagesCorner
  }

  func update(state: State) {
    if state.latestFont != font {
      font = state.latestFont
      let appKitFont = font.appKit()
      let name = (appKitFont.displayName ?? appKitFont.fontName).trimmingCharacters(in: .whitespacesAndNewlines)
      fontDescription = "\(name), \(appKitFont.pointSize.formatted()) pt"
    }
    if state.debug != debug {
      debug = state.debug
    }
  }

  // MARK: Font

  func chooseFont() {
    let manager = NSFontManager.shared
    manager.target = fontPanelTarget
    manager.setSelectedFont(font.appKit(), isMultiple: false)
    manager.orderFrontFontPanel(nil)
  }

  func resetFont() {
    setGuifont(Font(NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)))
  }

  func dispatch(_ action: any Action) {
    store.dispatch(action)
  }

  func selectVimrc(_ choice: VimrcChoice) {
    switch choice {
    case .standard: setVimrc(.default)
    case .norc: setVimrc(.norc)
    case .none: setVimrc(.none)
    case .custom: chooseVimrcFile()
    }
  }

  func chooseVimrcFile() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.showsHiddenFiles = true
    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/nvim")
    Task {
      guard await panel.begin() == .OK, let url = panel.url else {
        return
      }
      setVimrc(.custom(url))
    }
  }

  // MARK: Environment

  func addEnvironmentVariable() {
    environment.append(.init(name: "", value: ""))
  }

  func removeEnvironmentVariable(id: EnvironmentVariable.ID) {
    environment.removeAll { $0.id == id }
  }

  // MARK: Command line tool

  func refreshCommandStatus() {
    commandStatus = CommandLineTool.status
  }

  func installCommand() {
    perform(CommandLineTool.install)
  }

  func uninstallCommand() {
    perform(CommandLineTool.uninstall)
  }

  private func setGuifont(_ font: Font) {
    store.api.fastCall(APIFunctions.NvimSetOptionValue(
      name: "guifont",
      value: .string(font.guifontEntry),
    ))
  }

  private func setVimrc(_ vimrc: Vimrc) {
    UserDefaults.standard.vimrc = vimrc
    self.vimrc = UserDefaults.standard.vimrc
  }

  private func saveEnvironment() {
    var dictionary = [String: String]()
    var duplicates = Set<String>()
    for variable in environment {
      let name = variable.name.trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty else {
        continue
      }
      if dictionary.updateValue(variable.value, forKey: name) != nil {
        duplicates.insert(name)
      }
    }
    UserDefaults.standard.environmentOverlay = dictionary
    if duplicates != duplicateEnvironmentNames {
      duplicateEnvironmentNames = duplicates
    }
  }

  private func perform(_ change: () throws -> Void) {
    do {
      try change()
    } catch {
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = "Could not change the '\(CommandLineTool.name)' command."
      alert.informativeText = error.localizedDescription
      alert.runModal()
    }
    refreshCommandStatus()
  }
}

/// The font panel sends changeFont(_:) to its target, which has to be an object.
private final class FontPanelTarget: NSObject, NSFontChanging {
  private let currentFont: () -> NSFont?
  private let fontChanged: (Font) -> Void

  init(currentFont: @escaping () -> NSFont?, fontChanged: @escaping (Font) -> Void) {
    self.currentFont = currentFont
    self.fontChanged = fontChanged
  }

  func changeFont(_ sender: NSFontManager?) {
    guard let sender, let font = currentFont() else {
      return
    }
    fontChanged(Font(sender.convert(font)))
  }
}
