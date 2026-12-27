// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState
import Sparkle

final class MainMenuController: NSObject, Rendering {
  var renderContext: RenderContext! = nil

  let menu = NSMenu()

  var settingsClicked: (@MainActor () -> Void)? = nil

  /// The active window's, set by the app delegate as windows take turns.
  var store: Store! = nil {
    didSet {
      helpSearch.setAPI(store.api)
      if store !== oldValue {
        neovimMenus.show([], in: menu, before: NSApplication.shared.windowsMenu)
        needsNeovimMenus = true
      }
    }
  }

  private let settingsMenuItem = NSMenuItem(
    title: "Settings...",
    action: #selector(handleSettings),
    keyEquivalent: ",",
  )
  private let quitMenuItem = NSMenuItem(
    title: "Quit Nimb",
    action: #selector(handleQuit),
    keyEquivalent: "q",
  )
  private let openMenuItem = NSMenuItem(
    title: "Open",
    action: #selector(handleOpen),
    keyEquivalent: "o",
  )
  private let openFolderMenuItem = NSMenuItem(
    title: "Open Folder",
    action: #selector(handleOpenFolder),
    keyEquivalent: "o",
  )
  private let openRecentMenu = NSMenu(title: "Open Recent")
  private let saveMenuItem = NSMenuItem(
    title: "Save",
    action: #selector(handleSave),
    keyEquivalent: "s",
  )
  private let saveAsMenuItem = NSMenuItem(
    title: "Save As",
    action: #selector(handleSaveAs),
    keyEquivalent: "s",
  )
  private let editMenu = NSMenu(title: "Edit")
  private let undoItem = NSMenuItem(
    title: "Undo",
    action: #selector(handleUndo),
    keyEquivalent: "z",
  )
  private let redoItem = NSMenuItem(
    title: "Redo",
    action: #selector(handleRedo),
    keyEquivalent: "z",
  )
  private let cutItem = NSMenuItem(
    title: "Cut",
    action: #selector(handleCut),
    keyEquivalent: "x",
  )
  private let copyItem = NSMenuItem(
    title: "Copy",
    action: #selector(handleCopy),
    keyEquivalent: "c",
  )
  private let pasteItem = NSMenuItem(
    title: "Paste",
    action: #selector(handlePaste),
    keyEquivalent: "v",
  )
  private let selectAllItem = NSMenuItem(
    title: "Select All",
    action: #selector(handleSelectAll),
    keyEquivalent: "a",
  )
  private let viewMenu = NSMenu(title: "View")
  private lazy var helpSearch = HelpSearch { [weak self] tag in
    NSApplication.shared.sendAction(#selector(AppDelegate.showMainWindow(_:)), to: nil, from: nil)
    self?.store.api.nimbFast(method: "help", parameters: [.string(tag)])
  }

  private lazy var neovimMenus = NeovimMenus { [weak self] path in
    self?.store.api.runMenu(path: path)
  }

  private var needsNeovimMenus = false
  private var neovimMenusTask: Task<Void, Never>? = nil
  private var actionTask: Task<Void, Never>? = nil
  private var guifontAnnouncementTask: Task<Void, Never>? = nil

  private var workingDirectoryURL: URL? {
    state.workingDirectory.map { URL(filePath: $0, directoryHint: .isDirectory) }
  }

  init(updaterController: SPUStandardUpdaterController?) {
    super.init()

    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "About Nimb",
      action: #selector(AppDelegate.showAbout(_:)),
      keyEquivalent: "",
    )
    if let updaterController {
      appMenu.addItem(
        withTitle: "Check for Updates...",
        action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
        keyEquivalent: "",
      ).target = updaterController
    }
    appMenu.addItem(.separator())
    settingsMenuItem.target = self
    appMenu.addItem(settingsMenuItem)
    appMenu.addItem(.separator())
    let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
    let servicesMenu = NSMenu(title: "Services")
    servicesItem.submenu = servicesMenu
    NSApplication.shared.servicesMenu = servicesMenu
    appMenu.addItem(servicesItem)
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Hide Nimb", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(
      withTitle: "Hide Others",
      action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h",
    ).keyEquivalentModifierMask = [.option, .command]
    appMenu.addItem(
      withTitle: "Show All",
      action: #selector(NSApplication.unhideAllApplications(_:)),
      keyEquivalent: "",
    )
    appMenu.addItem(.separator())
    quitMenuItem.target = self
    appMenu.addItem(quitMenuItem)

    let fileMenu = NSMenu(title: "File")
    // Command-Shift-N, so Command-N still reaches Neovim as <D-n>.
    fileMenu.addItem(
      withTitle: "New Window",
      action: #selector(AppDelegate.newWindow(_:)),
      keyEquivalent: "n",
    ).keyEquivalentModifierMask = [.shift, .command]
    fileMenu.addItem(.separator())
    openMenuItem.target = self
    fileMenu.addItem(openMenuItem)
    openFolderMenuItem.target = self
    openFolderMenuItem.keyEquivalentModifierMask = [.shift, .command]
    fileMenu.addItem(openFolderMenuItem)
    openRecentMenu.delegate = self
    let openRecentMenuItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
    openRecentMenuItem.submenu = openRecentMenu
    fileMenu.addItem(openRecentMenuItem)
    fileMenu.addItem(.separator())
    fileMenu.addItem(makeItem("Connect to Running Neovim...", action: #selector(handleConnect)))
    fileMenu.addItem(.separator())
    saveMenuItem.target = self
    saveMenuItem.keyEquivalentModifierMask = [.command]
    fileMenu.addItem(saveMenuItem)
    saveAsMenuItem.target = self
    saveAsMenuItem.keyEquivalentModifierMask = [.shift, .command]
    fileMenu.addItem(saveAsMenuItem)
    fileMenu.addItem(.separator())
    fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    fileMenu.addItem(
      withTitle: "Close Window",
      action: #selector(MainWindowController.closeWindow(_:)),
      keyEquivalent: "w",
    ).keyEquivalentModifierMask = [.shift, .command]

    let editMenu = NSMenu(title: "Edit")
    undoItem.target = self
    editMenu.addItem(undoItem)
    redoItem.target = self
    redoItem.keyEquivalentModifierMask = [.shift, .command]
    editMenu.addItem(redoItem)
    editMenu.addItem(.separator())
    cutItem.target = self
    editMenu.addItem(cutItem)
    copyItem.target = self
    editMenu.addItem(copyItem)
    pasteItem.target = self
    editMenu.addItem(pasteItem)
    editMenu.addItem(.separator())
    selectAllItem.target = self
    editMenu.addItem(selectAllItem)
    editMenu.addItem(.separator())
    let findMenu = NSMenu(title: "Find")
    findMenu.items = [
      makeItem("Find...", action: #selector(handleFind), keyEquivalent: "f"),
      makeItem("Find Next", action: #selector(handleFindNext), keyEquivalent: "g"),
      makeItem(
        "Find Previous",
        action: #selector(handleFindPrevious),
        keyEquivalent: "g",
        keyEquivalentModifierMask: [.shift, .command],
      ),
      makeItem("Use Selection for Find", action: #selector(handleUseSelectionForFind), keyEquivalent: "e"),
    ]
    let findMenuItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
    findMenuItem.submenu = findMenu
    editMenu.addItem(findMenuItem)

    viewMenu.delegate = self

    // The standard items, so Command-M and friends do what they do in every
    // app rather than reaching Neovim as <D-…> chords.
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenu.addItem(.separator())
    windowMenu.addItem(
      withTitle: "Enter Full Screen",
      action: #selector(NSWindow.toggleFullScreen(_:)),
      keyEquivalent: "f",
    ).keyEquivalentModifierMask = [.control, .command]
    windowMenu.addItem(.separator())
    windowMenu.addItem(withTitle: "Editor", action: #selector(AppDelegate.showMainWindow(_:)), keyEquivalent: "")
    windowMenu.addItem(
      withTitle: "Bring All to Front",
      action: #selector(NSApplication.arrangeInFront(_:)),
      keyEquivalent: "",
    )
    NSApplication.shared.windowsMenu = windowMenu
    let helpMenu = NSMenu(title: "Help")
    NSApplication.shared.helpMenu = helpMenu
    NSApplication.shared.registerUserInterfaceItemSearchHandler(helpSearch)

    let submenus = [
      appMenu,
      fileMenu,
      editMenu,
      viewMenu,
      windowMenu,
      helpMenu,
    ]

    for submenu in submenus {
      let menuItem = NSMenuItem()
      menuItem.submenu = submenu
      menu.addItem(menuItem)
    }
  }

  func render() {
    neovimMenus.modes = state.mode?.menuModes ?? []
    if updates.isMenuUpdated || updates.isVimEnteredUpdated {
      needsNeovimMenus = true
    }
    if needsNeovimMenus, state.isVimEntered {
      needsNeovimMenus = false
      loadNeovimMenus()
    }
  }

  /// Also what `:set guifont=*` opens, as it does in other GUIs.
  @objc func handleFont() {
    let fontManager = NSFontManager.shared
    fontManager.target = self
    fontManager.setSelectedFont(state.latestFont.appKit(), isMultiple: false)
    fontManager.fontPanel(true)!.makeKeyAndOrderFront(nil)
  }

  /// Once the last of them is made: Neovim says so for each item.
  private func loadNeovimMenus() {
    let store = store!
    neovimMenusTask?.cancel()
    neovimMenusTask = Task {
      guard
        await (try? Task.sleep(for: .milliseconds(50))) != nil,
        let menus = try? await store.api.menus(),
        !Task.isCancelled, store === self.store
      else {
        return
      }
      neovimMenus.show(menus, in: menu, before: NSApplication.shared.windowsMenu)
    }
  }

  @objc private func handleSettings() {
    settingsClicked?()
  }

  @objc private func handleOpen() {
    let panel = NSOpenPanel()
    panel.directoryURL = workingDirectoryURL
    panel.canChooseDirectories = false
    panel.showsHiddenFiles = true
    guard panel.runModal() == .OK, let url = panel.url else {
      return
    }
    store.api.nimbFast(
      method: "edit",
      parameters: [.string(url.path(percentEncoded: false))],
    )
  }

  @objc private func handleOpenFolder() {
    let panel = NSOpenPanel()
    panel.directoryURL = workingDirectoryURL
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.showsHiddenFiles = true
    guard panel.runModal() == .OK, let url = panel.url else {
      return
    }
    store.api.nimbFast(
      method: "open_folder",
      parameters: [.string(url.path(percentEncoded: false))],
    )
  }

  @objc private func handleConnect() {
    store.api.nimbFast(method: "connect")
  }

  @objc private func handleFind() {
    store.api.nimbFast(method: "find.prompt")
  }

  @objc private func handleFindNext() {
    store.api.nimbFast(method: "find.next", parameters: [.boolean(false)])
  }

  @objc private func handleFindPrevious() {
    store.api.nimbFast(method: "find.next", parameters: [.boolean(true)])
  }

  @objc private func handleUseSelectionForFind() {
    store.api.nimbFast(method: "find.use_selection")
  }

  @objc private func handleSave() {
    Task {
      guard let buf = await getCurrentBufferInfo() else {
        return
      }
      // A buffer nvim has no file name for cannot be written; ask for one,
      // the way every other editor's Save does.
      if buf.name.isEmpty {
        saveAs(buffer: buf)
      } else {
        store.api.nimbFast(method: "write")
      }
    }
  }

  @objc private func handleSaveAs() {
    Task {
      guard let buf = await getCurrentBufferInfo() else {
        return
      }
      saveAs(buffer: buf)
    }
  }

  private func saveAs(buffer: (name: String, type: String)) {
    let validBuftypes: Set<String> = ["", "help"]
    guard validBuftypes.contains(buffer.type) else {
      return
    }

    let panel = NSSavePanel()
    panel.showsHiddenFiles = true
    panel.canCreateDirectories = true
    if buffer.name.isEmpty {
      panel.directoryURL = workingDirectoryURL ?? FileManager.default.homeDirectoryForCurrentUser
      panel.nameFieldStringValue = "Untitled"
    } else {
      let url = URL(filePath: buffer.name)
      panel.directoryURL = url.deletingLastPathComponent()
      panel.nameFieldStringValue = url.lastPathComponent
    }

    guard panel.runModal() == .OK, let url = panel.url else {
      return
    }
    store.api.nimbFast(
      method: "save_as",
      parameters: [.string(url.path(percentEncoded: false))],
    )
  }

  private func getCurrentBufferInfo() async -> (name: String, type: String)? {
    guard
      let name = try? await store.api.nvimBufGetName(bufferID: .current),
      let rawBuftype = try? await store.api.nvimGetOptionValue(
        name: "buftype",
        opts: ["buf": .integer(0)],
      ),
      case let .string(buftype) = rawBuftype
    else {
      return nil
    }

    return (
      name: name,
      type: buftype,
    )
  }

  @objc private func handleQuit() {
    NSApplication.shared.terminate(nil)
  }

  @objc private func handleIncreaseFontSize() {
    changeFontSize { min(60, $0 + 1) }
  }

  @objc private func handleDecreaseFontSize() {
    changeFontSize { max(7, $0 - 1) }
  }

  @objc private func handleResetFontSize() {
    changeFontSize { _ in NSFont.systemFontSize }
  }

  private func changeFontSize(_ modifier: (_ fontSize: Double) -> Double) {
    let currentFont = state.latestFont.appKit()
    let newFontSize = modifier(currentFont.pointSize)
    guard newFontSize != currentFont.pointSize else {
      return
    }
    let newFont = NSFontManager.shared.convert(
      currentFont,
      toSize: newFontSize,
    )
    setGuifont(to: Font(newFont))
  }

  /// Neovim reports the option back through option_set, which is what applies
  /// the font.
  private func setGuifont(to font: Font) {
    store.api.fastCall(APIFunctions.NvimSetOptionValue(
      name: "guifont",
      value: .string(font.guifontEntry),
    ))
  }

  /// Once the choice settles: the resize each font brings would wipe the message.
  private func announceGuifontPersist(for font: Font) {
    let store = store!
    guifontAnnouncementTask?.cancel()
    guifontAnnouncementTask = Task {
      guard await (try? Task.sleep(for: .seconds(1))) != nil else {
        return
      }
      store.api.fastCall(APIFunctions.NvimEcho(
        chunks: [[.string("Add 'set guifont=\(font.guifontEntry)' to your config to persist this font."), .string("")]],
        history: true,
      ))
    }
  }

  @objc private func handleUndo() {
    store.api.nimbFast(method: "undo")
  }

  @objc private func handleRedo() {
    store.api.nimbFast(method: "redo")
  }

  @objc private func handleSelectAll() {
    store.api.nimbFast(method: "select_all")
  }

  @objc private func handleCut() {
    Task {
      guard let text = await requestText(nimbMethod: "cut") else {
        return
      }
      write(toPasteboard: text)
    }
  }

  @objc private func handleCopy() {
    Task {
      guard let text = await requestText(nimbMethod: "buf_text_for_copy") else {
        return
      }
      write(toPasteboard: text)
    }
  }

  private func write(toPasteboard text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  @objc private func handlePaste() {
    guard
      let text = NSPasteboard.general.string(forType: .string)
    else {
      return
    }

    store.api.paste(text)
  }

  private func requestText(nimbMethod: String) async -> String? {
    guard
      let mode = state.mode,
      let modeInfo = state.modeInfo
    else {
      return nil
    }

    let shortName = modeInfo.cursorStyles[mode.cursorStyleIndex].shortName
    let firstCharacter = shortName?.lowercased().first
    if ["i", "n", "o", "r", "s", "v"].contains(firstCharacter) {
      guard
        let rawSuccess = try? await store.api.nimb(method: nimbMethod),
        case let .string(text) = rawSuccess
      else {
        return nil
      }
      return text
    }

    return nil
  }
}

extension MainMenuController: NSFontChanging {
  func changeFont(_ sender: NSFontManager?) {
    guard let sender else {
      return
    }
    let font = Font(sender.convert(state.latestFont.appKit()))
    setGuifont(to: font)
    announceGuifontPersist(for: font)
  }
}

extension MainMenuController: NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard isRendered else {
      return
    }
    switch menu {
    case viewMenu:
      menu.items = fontMenuLayout.map { item in
        switch item {
        case .currentFontDescription:
          let currentFont = state.font.appKit()
          let name = (currentFont.displayName ?? currentFont.fontName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          return makeItem("\(name), \(currentFont.pointSize)")

        case .select:
          return makeItem(
            "Select Font",
            action: #selector(handleFont),
            keyEquivalent: "t",
          )

        case .separator:
          return .separator()

        case .increaseSize:
          return makeItem(
            "Increase Font Size",
            action: #selector(handleIncreaseFontSize),
            keyEquivalent: "+",
          )

        case .decreaseSize:
          return makeItem(
            "Decrease Font Size",
            action: #selector(handleDecreaseFontSize),
            keyEquivalent: "-",
          )

        case .resetSize:
          return makeItem(
            "Reset Font Size",
            action: #selector(handleResetFontSize),
            keyEquivalent: "o",
            keyEquivalentModifierMask: [.control, .command],
          )
        }
      }

    case openRecentMenu:
      let urls = NSDocumentController.shared.recentDocumentURLs
      menu.items = urls.map { url in
        let item = makeItem(FileManager.default.displayName(atPath: url.path(percentEncoded: false)), action: #selector(handleOpenRecent))
        item.representedObject = url
        item.image = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        item.image?.size = .init(width: 16, height: 16)
        item.toolTip = url.path(percentEncoded: false)
        return item
      }
      if !urls.isEmpty {
        menu.addItem(.separator())
      }
      let clearItem = makeItem("Clear Menu", action: #selector(handleClearRecent))
      clearItem.isEnabled = !urls.isEmpty
      menu.addItem(clearItem)

    default:
      break
    }
  }

  @objc private func handleOpenRecent(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else {
      return
    }
    store.api.nimbFast(method: "open_paths", parameters: [.array([.string(url.path(percentEncoded: false))])])
  }

  @objc private func handleClearRecent() {
    NSDocumentController.shared.clearRecentDocuments(nil)
  }

  private func makeItem(
    _ title: String,
    action: Selector? = nil,
    keyEquivalent: String = "",
    keyEquivalentModifierMask: NSEvent.ModifierFlags = [.command],
  )
  -> NSMenuItem {
    let item = NSMenuItem(
      title: title,
      action: action,
      keyEquivalent: keyEquivalent,
    )
    item.target = self
    item.keyEquivalentModifierMask = keyEquivalentModifierMask
    return item
  }
}

private enum FontMenuItem {
  case currentFontDescription
  case select
  case separator
  case increaseSize
  case decreaseSize
  case resetSize
}

private let fontMenuLayout: [FontMenuItem] = [
  .currentFontDescription,
  .select,
  .separator,
  .increaseSize,
  .decreaseSize,
  .resetSize,
]
