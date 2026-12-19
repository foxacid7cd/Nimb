// SPDX-License-Identifier: MIT

import AppKit
import CustomDump
import NimbCore
import NimbNeovim
import NimbState
import Synchronization
import UserNotifications

public class AppDelegate: NSObject, NSApplicationDelegate, Rendering {
  private enum RecoveryChoice {
    case restart
    case quit
  }

  public var renderContext: RenderContext! = nil

  private var mainMenuController: MainMenuController? = nil
  private var mainWindowController: MainWindowController? = nil
  private var settingsWindowController: SettingsWindowController? = nil
  private var neovim: Neovim? = nil
  private var store: Store? = nil
  private var alertsTask: Task<Void, Never>? = nil
  private var notifiesTask: Task<Void, Never>? = nil
  private var settingsRequestsTask: Task<Void, Never>? = nil
  private var updatesTask: Task<Void, Never>? = nil

  private nonisolated let pendingStateAndUpdates = Mutex<Store.Update?>(nil)

  private var appliedGuifont: String? = nil
  private var isTerminatingAfterNeovimExit = false

  /// Files handed over by Launch Services, held until startup has run the user's
  /// config: the first ones arrive before the process has even been spawned.
  private var pendingOpenURLs = [URL]()
  private var isNeovimAttached = false
  private var isVimEntered = false

  private var cursorBlinkTask: Task<Void, Never>? = nil
  private var renderingWhileHiddenActivity: NSObjectProtocol? = nil

  /// Runs while the server `:restart` or `:connect` handed over to stays
  /// reachable, since there is no process of its own to wait on.
  private var reattachTask: Task<Void, any Error>? = nil
  private var isAwaitingReattachTask = false
  private var lastClosedChannelNumber: Int? = nil
  private var channelClosures = [(number: Int, continuation: CheckedContinuation<Void, Never>)]()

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

  /// A nimb://open URL lists each path, or stdin file, followed by its optional
  /// line, column and wait marker.
  private static func openTargets(_ url: URL) -> [Value] {
    if url.isFileURL {
      return [.string(url.path(percentEncoded: false))]
    }
    guard
      url.scheme == "nimb", url.host() == "open",
      let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    else {
      return []
    }
    var targets = [[Value: Value]]()
    for item in queryItems {
      guard let value = item.value else {
        continue
      }
      switch item.name {
      case "path",
           "stdin":
        targets.append([.string(item.name): .string(value)])

      case "column",
           "line":
        guard !targets.isEmpty, let number = Int(value) else {
          continue
        }
        targets[targets.count - 1][.string(item.name)] = .integer(number)

      case "wait":
        guard !targets.isEmpty else {
          continue
        }
        targets[targets.count - 1][.string(item.name)] = .string(value)

      default:
        break
      }
    }
    return targets.map(Value.dictionary)
  }

  public func render() {
    renderChildren(mainMenuController!, mainWindowController!)
    if let settingsWindowController {
      renderChildren(settingsWindowController)
    }
  }

  public func applicationDidFinishLaunching(_: Notification) {
    let initialState = State(
      debug: UserDefaults.standard.debug,
      font: Self.lastGuifont(),
    )

    // Applied here rather than from isDebugUpdated, which never carries it: the
    // flag is restored into the initial state rather than toggled into it.
    renderStats.isEnabled = initialState.debug.isFrameStatsLoggingEnabled
    if UserDefaults.standard.rendersWhileHidden {
      renderingWhileHiddenActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .latencyCritical],
        reason: "Rendering while hidden for measurements",
      )
    }

    let neovim = Neovim()
    neovim.api.handleRequests(with: Clipboard.handle)
    self.neovim = neovim

    let store = Store(api: neovim.api, initialState: initialState)
    self.store = store

    setupInitialControllers(store: store, initialFont: initialState.font)

    Task { @MainActor [weak self] in
      guard let self else {
        return
      }
      setupBindings(store: store)
      await runNeovim(neovim, store: store)
    }

    logger.debug("Application did finish launching")
  }

  public func application(_: NSApplication, open urls: [URL]) {
    mainWindowController?.showWindow()
    pendingOpenURLs.append(contentsOf: urls)
    openPendingURLs()
  }

  /// Quitting from the Dock, the Apple menu or a logout never reaches the menu
  /// handler. Neovim is asked to quit instead, and terminating is left to the
  /// process exiting, so a cancelled prompt leaves everything running.
  public func applicationShouldTerminate(
    _: NSApplication,
  )
    -> NSApplication.TerminateReply
  {
    if isTerminatingAfterNeovimExit {
      return .terminateNow
    }
    guard let store, isNeovimAttached else {
      return .terminateNow
    }
    // Neovim may ask about unsaved changes, which only the window shows.
    mainWindowController?.showWindow()
    store.api.nimbFast(method: "quit_all")
    return .terminateCancel
  }

  public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
    mainWindowController?.showWindow()
    return false
  }

  public func applicationWillTerminate(_: Notification) {
    logger.debug("Application will terminate")
  }

  public func applicationDidBecomeActive(_: Notification) {
    store?.dispatch(Actions.SetApplicationActive(value: true))
    reportFocus()
  }

  public func applicationWillResignActive(_: Notification) {
    store?.dispatch(Actions.SetApplicationActive(value: false))
    reportFocus(isActive: false)
  }

  @objc func showMainWindow(_: Any?) {
    mainWindowController?.showWindow()
  }

  /// Drives FocusGained and FocusLost, which Neovim fires only when told.
  private func reportFocus(isActive: Bool = NSApplication.shared.isActive) {
    guard isNeovimAttached, let store else {
      return
    }
    store.api.fastCall(APIFunctions.NvimUISetFocus(gained: isActive))
  }

  private func openPendingURLs() {
    guard isNeovimAttached, isVimEntered, !pendingOpenURLs.isEmpty, let store else {
      return
    }
    let targets = pendingOpenURLs.flatMap(Self.openTargets)
    pendingOpenURLs.removeAll()
    guard !targets.isEmpty else {
      return
    }

    store.api.nimbFast(method: "open_paths", parameters: [.array(targets)])
  }

  private func restartCursorBlinking(state: State) {
    cursorBlinkTask?.cancel()
    cursorBlinkTask = nil

    let style = state.currentCursorStyle
    guard
      // A window not taking keys shows a steady cursor: there is nothing for
      // a blink to draw attention to.
      state.isWindowKey,
      let blinkWait = style?.blinkWait, blinkWait > 0,
      let blinkOn = style?.blinkOn, blinkOn > 0,
      let blinkOff = style?.blinkOff, blinkOff > 0
    else {
      // Any of the three at zero turns blinking off, so the cursor stays on.
      if !state.cursorBlinkingPhase {
        store?.dispatch(Actions.SetCursorBlinkingPhase(value: true))
      }
      return
    }

    if !state.cursorBlinkingPhase {
      store?.dispatch(Actions.SetCursorBlinkingPhase(value: true))
    }
    cursorBlinkTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(blinkWait))
        while true {
          self?.store?.dispatch(Actions.SetCursorBlinkingPhase(value: false))
          try await Task.sleep(for: .milliseconds(blinkOff))
          self?.store?.dispatch(Actions.SetCursorBlinkingPhase(value: true))
          try await Task.sleep(for: .milliseconds(blinkOn))
        }
      } catch {
        // Cancelled by the next restart, which shows the cursor itself.
      }
    }
  }

  /// 'guifont' and 'linespace' together, so a batch changing both ends in one
  /// font rather than the second undoing the first.
  private func applyFontOptionsIfNeeded(state: State) {
    // Before startup ends these are Neovim's defaults, which would show for a
    // frame before the config replaces them.
    guard state.isVimEntered else {
      return
    }
    var font = state.font
    if case let .string(guifont)? = state.rawOptions["guifont"], guifont != appliedGuifont {
      appliedGuifont = guifont
      if guifont == "*" {
        mainMenuController?.handleFont()
        return
      }
      let resolved = Font.parseGuifont(guifont)
        .lazy
        .compactMap { entry in
          NSFont(name: entry.name, size: entry.size ?? state.font.appKit().pointSize)
        }
        .first
      if let resolved {
        font = Font(resolved)
        UserDefaults.standard.set(guifont, forKey: "lastGuifont")
      }
    }
    if case let .integer(lineSpace)? = state.rawOptions["linespace"] {
      font = font.withLineSpace(Double(lineSpace))
    } else {
      font = font.withLineSpace(state.font.lineSpace)
    }
    if font != state.font {
      store?.dispatch(Actions.SetFont(value: font))
    }
  }

  /// Called from the main actor already, so it renders inline rather than in a
  /// task that could paint out of order with the next frame's.
  private func render(state: State, updates: State.Updates, redrawReceivedAt: TimeInterval?) {
    if !isNeovimAttached {
      // Updates only start once the UI is attached, so the first one is the
      // signal that API calls will be answered.
      isNeovimAttached = true
      reportFocus()
    }
    if isVimEntered != state.isVimEntered {
      isVimEntered = state.isVimEntered
      openPendingURLs()
    }
    if updates.isRawOptionsUpdated || updates.isVimEnteredUpdated {
      applyFontOptionsIfNeeded(state: state)
    }
    // Both restart the cycle: a moved cursor waits out blinkwait again, and a
    // mode change may have brought a different set of timings with it.
    if updates.isCursorUpdated || updates.isModeUpdated || updates.isWindowKeyUpdated {
      restartCursorBlinking(state: state)
    }
    if updates.isPendingReattachUpdated, let pendingReattach = state.pendingReattach {
      reattach(pendingReattach)
    }
    // After the reattach above: a server announces its successor before closing.
    if updates.isClosedChannelUpdated, let closedChannelNumber = state.closedChannelNumber {
      channelClosed(closedChannelNumber)
    }
    if updates.isAppearanceUpdated {
      renderStats.count(.appearanceUpdatedFrames)
    }
    measuringRenderStage("frame hop", .frameHop) {
      update(renderContext: .init(state: state, updates: updates, redrawReceivedAt: redrawReceivedAt))
      render()
    }
    renderStats.frameCompleted()
  }

  private func reattach(_ pendingReattach: State.PendingReattach) {
    guard let neovim, let store else {
      return
    }
    let outerGridSize = renderContext?.state.outerGrid?.size
    appliedGuifont = nil
    neovim.prepareForReattach()
    reattachTask = Task {
      do {
        await store.dispatchAndWait(Actions.ResetState(initialState: restartState()))
        let channelNumber = try await neovim.reattach(
          to: pendingReattach.address,
          channelConfig: pendingReattach.channelConfig,
          outerGridSize: outerGridSize,
        )
        await closure(ofChannel: channelNumber)
      } catch {
        // Awaited, the failure goes to runNeovim's recovery prompt instead.
        guard isAwaitingReattachTask else {
          await show(alert: .init(error))
          return
        }
        throw error
      }
    }
  }

  /// Channels close in the order they were numbered, so a later number closing
  /// means an earlier one has too.
  private func channelClosed(_ number: Int) {
    lastClosedChannelNumber = number
    let closed = channelClosures.filter { $0.number <= number }
    channelClosures.removeAll { $0.number <= number }
    for closure in closed {
      closure.continuation.resume()
    }
  }

  private func closure(ofChannel number: Int) async {
    if let lastClosedChannelNumber, lastClosedChannelNumber >= number {
      return
    }
    await withCheckedContinuation { continuation in
      channelClosures.append((number, continuation))
    }
  }

  private func runNeovim(_ neovim: Neovim, store: Store) async {
    var isRestart = false
    var restartOuterGridSize: IntegerSize? = nil

    while true {
      do {
        var termination =
          if isRestart {
            try await neovim.restart(outerGridSize: restartOuterGridSize)
          } else {
            try await neovim.bootstrap()
          }
        while neovim.consumeExpectedServerExit(), let reattachTask {
          isAwaitingReattachTask = true
          defer { isAwaitingReattachTask = false }
          try await reattachTask.value
          termination = .init(status: 0, reason: .exit, standardError: "")
        }
        if
          termination.status == 0,
          let reportedStatus = renderContext?.state.errorExitStatus,
          reportedStatus != 0
        {
          termination.status = Int32(clamping: reportedStatus)
        }
        logger.debug("Neovim process terminated with status \(termination.status)")

        isNeovimAttached = false
        isVimEntered = false
        if termination.reason == .exit, termination.status == 0 {
          terminateAfterNeovimExit()
          return
        }

        guard await recoveryChoice(termination: termination) == .restart else {
          terminateAfterNeovimExit()
          return
        }
      } catch {
        isNeovimAttached = false
        isVimEntered = false
        logger.error("Could not start Neovim: \(String(customDumping: error))")
        guard await recoveryChoice(startupError: error) == .restart else {
          terminateAfterNeovimExit()
          return
        }
      }

      cursorBlinkTask?.cancel()
      cursorBlinkTask = nil
      appliedGuifont = nil
      restartOuterGridSize = renderContext?.state.outerGrid?.size
      await store.dispatchAndWait(Actions.ResetState(initialState: restartState()))
      isRestart = true
    }
  }

  private func restartState() -> State {
    State(
      debug: UserDefaults.standard.debug,
      font: renderContext?.state.font ?? .init(),
      isApplicationActive: NSApplication.shared.isActive,
      isWindowKey: mainWindowController?.window?.isKeyWindow == true,
    )
  }

  private func recoveryChoice(
    termination: Neovim.Termination? = nil,
    startupError: (any Error)? = nil,
  ) async
  -> RecoveryChoice {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = termination == nil
      ? "Neovim could not start"
      : "Neovim stopped unexpectedly"

    var details = ""
    if let termination {
      alert.informativeText =
        termination.reason == .exit
          ? "Neovim exited with status \(termination.status)."
          : "Neovim was terminated by signal \(termination.status)."
      details = termination.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let startupError {
      alert.informativeText = "Nimb could not initialize its embedded Neovim process."
      details = String(customDumping: startupError)
    }

    if !details.isEmpty {
      let textView = NSTextView(frame: .init(x: 0, y: 0, width: 480, height: 140))
      textView.string = details
      textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      textView.isEditable = false
      textView.isSelectable = true
      let scrollView = NSScrollView(frame: textView.frame)
      scrollView.hasVerticalScroller = true
      scrollView.borderType = .bezelBorder
      scrollView.documentView = textView
      alert.accessoryView = scrollView
    }

    alert.addButton(withTitle: "Restart Neovim")
    alert.addButton(withTitle: "Quit Nimb")

    let response: NSApplication.ModalResponse =
      if let window = mainWindowController?.window, window.isVisible {
        await withCheckedContinuation { continuation in
          alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
      } else {
        alert.runModal()
      }
    return response == .alertFirstButtonReturn ? .restart : .quit
  }

  private func terminateAfterNeovimExit() {
    isTerminatingAfterNeovimExit = true
    NSApplication.shared.terminate(nil)
  }

  private func setupBindings(store: Store) {
    alertsTask = Task {
      do {
        for await alert in store.alerts {
          try Task.checkCancellation()

          await show(alert: alert)
        }
      } catch { }
    }
    notifiesTask = Task { [weak self] in
      for await notify in store.notifies {
        self?.post(notify)
      }
    }
    settingsRequestsTask = Task { [weak self] in
      for await tab in store.settingsRequests {
        self?.showSettings(store: store, tab: tab)
      }
    }
    updatesTask = Task { [weak self] in
      await self?.runUpdatesLoop(store: store)
    }
  }

  /// Explicitly off the main actor, which a bare `Task` would inherit from the
  /// app target's default. The hop back happens once per coalesced frame.
  @concurrent
  private nonisolated func runUpdatesLoop(store: Store) async {
    do {
      for await (state, updates, redrawReceivedAt) in store.updates {
        try Task.checkCancellation()

        let shouldCreateRenderTask = pendingStateAndUpdates.withLock { value in
          defer {
            if var previous = value {
              previous.updates.formUnion(updates)
              value = (state, previous.updates, redrawReceivedAt ?? previous.redrawReceivedAt)
            } else {
              value = (state, updates, redrawReceivedAt)
            }
          }
          return value == nil
        }

        if shouldCreateRenderTask {
          Task { @MainActor in
            let stateAndUpdates = pendingStateAndUpdates.withLock { value in
              defer { value = nil }
              return value
            }
            guard let (state, updates, redrawReceivedAt) = stateAndUpdates else {
              return
            }
            if updates.isOuterGridLayoutUpdated, let outerGrid = state.outerGrid {
              mainWindowController?.saveWindowGeometry(
                outerGridSize: outerGrid.size,
              )
            }
            if updates.isDebugUpdated {
              UserDefaults.standard.debug = state.debug
              renderStats.isEnabled = state.debug.isFrameStatsLoggingEnabled
            }
            if updates.isErrorExitStatusUpdated {
              logger.error("Neovim process emitted erorr exit UI event with status \(state.errorExitStatus ?? 0)")
            }
            self.render(state: state, updates: updates, redrawReceivedAt: redrawReceivedAt)
          }
        }
      }
      logger.debug("Store state updates loop ended")
    } catch is CancellationError {
      logger.debug("Store state updates loop cancelled")
    } catch {
      logger.error("Store state updates loop error: \(error)")
      await showCriticalAlert(error: error)
    }
  }

  private func showSettings(store: Store, tab: String? = nil) {
    if settingsWindowController == nil {
      settingsWindowController = .init(store: store)
      renderChildren(settingsWindowController!)
    }
    if let tab {
      settingsWindowController!.selectTab(named: tab)
    }
    settingsWindowController!.showWindow(nil)
  }

  private func setupInitialControllers(store: Store, initialFont: Font) {
    mainMenuController = MainMenuController(store: store)
    mainMenuController!.settingsClicked = { [unowned self] in
      showSettings(store: store)
    }
    NSApplication.shared.mainMenu = mainMenuController!.menu

    mainWindowController = MainWindowController(
      store: store,
      minOuterGridSize: .init(columnsCount: 80, rowsCount: 24),
    )
    mainWindowController!.showInitialWindow(
      outerGridSize: Neovim.initialOuterGridSize,
      font: initialFont,
    )
  }

  private func showCriticalAlert(error: Error) async {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Something went wrong!"
    alert.informativeText = "Store state updates loop ended with uncaught error"
    alert.addButton(withTitle: "Details")
    alert.addButton(withTitle: "Close")
    await withCheckedContinuation { continuation in
      alert
        .beginSheetModal(
          for: mainWindowController!.window!,
        ) { response in
          switch response {
          case .alertFirstButtonReturn:
            let temporaryDirectoryURL = URL(
              fileURLWithPath: NSTemporaryDirectory(),
              isDirectory: true,
            )
            let logFileName =
              "Nimb-error-log-\(ProcessInfo().globallyUniqueString).txt"
            let temporaryFileURL = temporaryDirectoryURL
              .appending(component: logFileName)

            try! String(customDumping: error).data(using: .utf8)!.write(
              to: temporaryFileURL,
              options: [],
            )
            NSWorkspace.shared.open(temporaryFileURL)

          default:
            break
          }

          continuation.resume(returning: ())
        }
    }
  }

  private func show(alert: Alert) async {
    let appKitAlert = NSAlert()
    appKitAlert.alertStyle = .warning
    appKitAlert.messageText = alert.message
    appKitAlert.addButton(withTitle: "Close")
    mainWindowController!.showWindow()
    await appKitAlert.beginSheetModal(for: mainWindowController!.window!)
  }

  /// Only while Nimb is in the background, where Neovim's own message area
  /// cannot be seen.
  private func post(_ notify: NimbNotify) {
    guard !NSApplication.shared.isActive else {
      return
    }
    let content = UNMutableNotificationContent()
    content.title = notify.title ?? "Neovim"
    content.body = notify.message
    switch notify.level {
    case 3:
      content.subtitle = "Warning"

    case 4...:
      content.subtitle = "Error"
      content.sound = .default

    default:
      break
    }
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { isGranted, _ in
      if isGranted {
        center.add(request)
      }
    }
  }
}
