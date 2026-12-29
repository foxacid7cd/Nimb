// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState
import Sparkle

public class AppDelegate: NSObject, NSApplicationDelegate {
  private var mainMenuController: MainMenuController? = nil
  private var settingsWindowController: SettingsWindowController? = nil
  private weak var settingsSession: EditorSession? = nil
  private lazy var aboutWindowController = AboutWindowController()
  private var sessions = [EditorSession]()
  /// The session whose window was key last, which the menus act on.
  private weak var activeSession: EditorSession? = nil
  private var isQuitRequested = false
  /// Files to open, collected until launching finishes; nil after.
  private var launchURLs: [URL]? = []
  private var isTerminatingAfterNeovimExit = false
  private var renderingWhileHiddenActivity: NSObjectProtocol? = nil
  private var updaterController: SPUStandardUpdaterController? = nil

  override public init() {
    super.init()
  }

  /// The font the last session ended up with, so the restored window size
  /// fits the grid from the first frame instead of after the config sets it.
  private static func lastGuifont() -> Font {
    guard let guifont = UserDefaults.standard.string(forKey: "lastGuifont") else {
      return .init()
    }
    let resolved = Font.parseGuifont(guifont)
      .lazy
      .compactMap { NSFont(name: $0.name, size: $0.size ?? NSFont.systemFontSize) }
      .first
    return resolved.map(Font.init) ?? .init()
  }

  private static func existingDirectory(_ path: String?) -> URL? {
    var isDirectory: ObjCBool = false
    guard let path, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
      return nil
    }
    return URL(filePath: path, directoryHint: .isDirectory)
  }

  public func applicationDidFinishLaunching(_: Notification) {
    NSApplication.shared.appearance = UserDefaults.standard.appAppearance.appKit

    // Applied here rather than from isDebugUpdated, which never carries it: the
    // flag is restored into the initial state rather than toggled into it.
    renderStats.isEnabled = UserDefaults.standard.debug.isFrameStatsLoggingEnabled
    if UserDefaults.standard.rendersWhileHidden {
      renderingWhileHiddenActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .latencyCritical],
        reason: "Rendering while hidden for measurements",
      )
    }

    // Builds without a feed, all but those from make archive, update by being rebuilt.
    if let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty {
      updaterController = .init(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    mainMenuController = MainMenuController(updaterController: updaterController)
    mainMenuController!.settingsClicked = { [unowned self] in
      if let activeSession {
        showSettings(session: activeSession)
      }
    }
    NSApplication.shared.mainMenu = mainMenuController!.menu
    NSApplication.shared.registerServicesMenuSendTypes([.string], returnTypes: [.string])
    NSApplication.shared.servicesProvider = self

    let requests = OpenRequest.requests(for: launchURLs ?? [])
    launchURLs = nil
    // Launched by the nimb command, every window gets its environment.
    let invocation = requests.lazy.compactMap(\.environment).first
      .map { Neovim.Invocation(arguments: [], environment: $0) }
    let opensOwnWindows = !requests.isEmpty && requests.allSatisfy(\.opensNewWindow)

    var restorableWindows = UserDefaults.standard.restorableWindows
    // Not reopening still keeps the frame of the window that was in front.
    if !UserDefaults.standard.reopensWindowsAfterQuit, var front = restorableWindows.last {
      front.workingDirectory = nil
      restorableWindows = opensOwnWindows ? [] : [front]
    }
    if restorableWindows.isEmpty, !opensOwnWindows {
      openSession(font: Self.lastGuifont(), invocation: invocation)
    }
    for restorable in restorableWindows {
      openSession(
        font: Self.lastGuifont(),
        placement: .restoring(restorable),
        workingDirectory: Self.existingDirectory(restorable.workingDirectory),
        invocation: invocation,
      )
    }
    open(requests)

    logger.debug("Application did finish launching")
  }

  public func application(_: NSApplication, open urls: [URL]) {
    // Launching to open files sends them before the launch finishes.
    if launchURLs != nil {
      launchURLs!.append(contentsOf: urls)
      return
    }
    open(OpenRequest.requests(for: urls))
  }

  /// Quitting from the Dock, the Apple menu or a logout never reaches the menu
  /// handler. Every Neovim is asked to quit instead, and terminating is left to
  /// the last one exiting, so a cancelled prompt leaves its window running.
  public func applicationShouldTerminate(
    _: NSApplication,
  )
    -> NSApplication.TerminateReply
  {
    if isTerminatingAfterNeovimExit {
      return .terminateNow
    }
    let attachedSessions = sessions.filter(\.isNeovimAttached)
    guard !attachedSessions.isEmpty else {
      return .terminateNow
    }
    isQuitRequested = true
    saveRestorableWindows(sessions)
    for session in attachedSessions {
      session.quit()
    }
    return .terminateCancel
  }

  public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows {
      activeSession?.showWindow()
    }
    return false
  }

  public func applicationDockMenu(_: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "")
      .target = self
    return menu
  }

  public func applicationWillTerminate(_: Notification) {
    logger.debug("Application will terminate")
  }

  public func applicationDidBecomeActive(_: Notification) {
    for session in sessions {
      session.setApplicationActive(true)
    }
  }

  public func applicationWillResignActive(_: Notification) {
    for session in sessions {
      session.setApplicationActive(false)
    }
  }

  @objc func showMainWindow(_: Any?) {
    activeSession?.showWindow()
  }

  @objc func showAbout(_: Any?) {
    Task {
      await aboutWindowController.show()
    }
  }

  @objc func newWindow(_: Any?) {
    let state = activeSession?.renderContext?.state
    openSession(
      font: state?.font ?? Self.lastGuifont(),
      workingDirectory: Self.existingDirectory(state?.workingDirectory),
    )
  }

  /// The service Finder offers for folders, declared in Project.swift.
  @objc(newWindowAtFolder:userData:error:)
  func newWindow(
    atFolder pasteboard: NSPasteboard,
    userData _: String?,
    error _: AutoreleasingUnsafeMutablePointer<NSString>,
  ) {
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    for url in urls ?? [] {
      openSession(
        font: activeSession?.renderContext?.state.font ?? Self.lastGuifont(),
        workingDirectory: Self.existingDirectory(url.path(percentEncoded: false)),
      )
    }
    NSApplication.shared.activate()
  }

  private func open(_ requests: [OpenRequest]) {
    for request in requests {
      let session =
        if let activeSession, !request.opensNewWindow {
          activeSession
        } else {
          openSession(
            font: activeSession?.renderContext?.state.font ?? Self.lastGuifont(),
            workingDirectory: Self.existingDirectory(request.workingDirectory),
            invocation: request.environment.map { .init(arguments: request.arguments, environment: $0) },
          )
        }
      session.open(request)
    }
  }

  @discardableResult
  private func openSession(
    font: Font,
    placement: MainWindowController.Placement? = nil,
    workingDirectory: URL? = nil,
    invocation: Neovim.Invocation? = nil,
  )
  -> EditorSession {
    // A quit cancelled in some window must not end the one opened after it.
    isQuitRequested = false
    let session = EditorSession(
      initialState: State(
        debug: UserDefaults.standard.debug,
        font: font
          .withDisplayScale(NSScreen.main.map { Double($0.backingScaleFactor) } ?? 2)
          .withLigaturesEnabled(UserDefaults.standard.isLigaturesEnabled)
          .withThinStrokes(UserDefaults.standard.thinStrokes),
        isApplicationActive: NSApplication.shared.isActive,
        messagesCorner: UserDefaults.standard.messagesCorner,
      ),
      placement: placement ?? .following(activeSession?.windowController),
      workingDirectory: workingDirectory,
      invocation: invocation,
    )
    session.delegate = self
    sessions.append(session)
    activate(session)
    session.start()
    return session
  }

  private func activate(_ session: EditorSession) {
    activeSession = session
    mainMenuController!.store = session.store
    if let renderContext = session.renderContext {
      mainMenuController!.update(renderContext: renderContext)
    }
  }

  private func showSettings(session: EditorSession, tab: String? = nil) {
    if settingsWindowController == nil || settingsSession !== session {
      settingsWindowController?.close()
      settingsWindowController = .init(
        store: session.store,
        setLigaturesEnabled: { [weak self] isEnabled in
          self?.sessions.forEach { $0.store.dispatch(Actions.SetLigaturesEnabled(value: isEnabled)) }
        },
        setThinStrokes: { [weak self] thinStrokes in
          self?.sessions.forEach { $0.store.dispatch(Actions.SetThinStrokes(value: thinStrokes)) }
        },
        applyCommandLineSetting: { [weak self] in
          self?.sessions.forEach { $0.reportChanges() }
        },
        setMessagesCorner: { [weak self] corner in
          self?.sessions.forEach { $0.store.dispatch(Actions.SetMessagesCorner(value: corner)) }
        },
      )
      settingsSession = session
      if let renderContext = session.renderContext {
        settingsWindowController!.update(renderContext: renderContext)
        settingsWindowController!.render()
      }
    }
    if let tab {
      settingsWindowController!.selectTab(named: tab)
    }
    settingsWindowController!.showWindow(nil)
  }

  /// Back to front, so the window in front at quit is opened last and ends up
  /// in front again.
  private func saveRestorableWindows(_ sessions: [EditorSession]) {
    let frontToBack = NSApplication.shared.orderedWindows
    let ordered = sessions.sorted { first, second in
      let firstIndex = first.windowController.window.flatMap { frontToBack.firstIndex(of: $0) } ?? .max
      let secondIndex = second.windowController.window.flatMap { frontToBack.firstIndex(of: $0) } ?? .max
      return firstIndex > secondIndex
    }
    UserDefaults.standard.restorableWindows = ordered.map(\.windowController.restorableWindow)
  }

  private func terminateAfterNeovimExit() {
    isTerminatingAfterNeovimExit = true
    NSApplication.shared.terminate(nil)
  }
}

extension AppDelegate: EditorSessionDelegate {
  func isOnlySession(_ session: EditorSession) -> Bool {
    sessions.allSatisfy { $0 === session }
  }

  func sessionDidRender(_ session: EditorSession) {
    if session === activeSession, let renderContext = session.renderContext {
      mainMenuController?.update(renderContext: renderContext)
      mainMenuController?.render()
    }
    if session === settingsSession, let settingsWindowController, let renderContext = session.renderContext {
      settingsWindowController.update(renderContext: renderContext)
      settingsWindowController.render()
    }
  }

  func sessionDidBecomeKey(_ session: EditorSession) {
    activate(session)
  }

  /// The last window either hides with its Neovim still running, or quits.
  /// Any other closes its Neovim, which asks about unsaved changes first.
  func sessionWindowShouldClose(_ session: EditorSession) {
    if !isOnlySession(session) {
      session.quit()
    } else if UserDefaults.standard.keepsNeovimRunningWhenWindowCloses {
      session.windowController.hideWindow()
    } else {
      NSApplication.shared.terminate(nil)
    }
  }

  func sessionDidRequestFontPanel(_ session: EditorSession) {
    activate(session)
    mainMenuController?.handleFont()
  }

  func session(_ session: EditorSession, didRequestSettingsTab tab: String?) {
    showSettings(session: session, tab: tab)
  }

  func sessionDidRequestNewWindow(_ session: EditorSession) {
    activate(session)
    newWindow(nil)
  }

  func sessionDidEnd(_ session: EditorSession) {
    // Neovim quitting by itself in the last window leaves that one to reopen.
    if !isQuitRequested, isOnlySession(session) {
      saveRestorableWindows([session])
    }
    sessions.removeAll { $0 === session }
    if settingsSession === session {
      settingsWindowController?.close()
      settingsWindowController = nil
    }
    let remainingAreStarting = sessions.allSatisfy { !$0.isNeovimAttached }
    if sessions.isEmpty || (isQuitRequested && remainingAreStarting) {
      terminateAfterNeovimExit()
      return
    }
    if activeSession == nil || activeSession === session {
      let next = sessions.last { $0.windowController.window?.isVisible == true } ?? sessions.last!
      activate(next)
    }
  }
}
