// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState
import Synchronization
import UserNotifications

@MainActor
protocol EditorSessionDelegate: AnyObject {
  func isOnlySession(_ session: EditorSession) -> Bool
  func sessionDidRender(_ session: EditorSession)
  func sessionDidBecomeKey(_ session: EditorSession)
  func sessionWindowShouldClose(_ session: EditorSession)
  func sessionDidRequestFontPanel(_ session: EditorSession)
  func session(_ session: EditorSession, didRequestSettingsTab tab: String?)
  func sessionDidRequestNewWindow(_ session: EditorSession)
  func sessionDidEnd(_ session: EditorSession)
}

/// One window and the Neovim process behind it.
final class EditorSession: Rendering {
  private enum RecoveryChoice {
    case restart
    case close
  }

  /// By the application's appearance, since a window's own follows the colorscheme.
  private static var background: Neovim.Background {
    NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
  }

  var renderContext: RenderContext! = nil
  weak var delegate: EditorSessionDelegate? = nil

  let store: Store
  let windowController: MainWindowController
  private(set) var isNeovimAttached = false

  private let neovim: Neovim
  private let initialFont: Font
  private var alertsTask: Task<Void, Never>? = nil
  private var notifiesTask: Task<Void, Never>? = nil
  private var settingsRequestsTask: Task<Void, Never>? = nil
  private var newWindowRequestsTask: Task<Void, Never>? = nil
  private var updatesTask: Task<Void, Never>? = nil
  private var runTask: Task<Void, Never>? = nil

  private nonisolated let pendingStateAndUpdates = Mutex<Store.Update?>(nil)

  private var appliedGuifont: String? = nil
  private var isEnded = false

  /// Handed over by Launch Services, held until startup has run the user's
  /// config: the first ones arrive before the process has even been spawned.
  private var pendingOpenRequests = [OpenRequest]()
  private var isVimEntered = false
  /// What Neovim was last told, so a background window does not get FocusLost
  /// again on every app switch. nil for a server not told anything yet.
  private var reportedFocus: Bool? = nil
  private var appliedLangmap: String? = nil
  private var isCommandLineFloating = false
  private var lastMessageNumber = 0
  private var reportedCommandLinePosition: IntegerPoint? = nil
  private var keyboardLayoutObserver: NSObjectProtocol? = nil
  private var appearanceObservation: NSKeyValueObservation? = nil

  private var cursorBlinkTask: Task<Void, Never>? = nil
  private var progressExpiryTask: Task<Void, Never>? = nil

  /// Runs while the server `:restart` or `:connect` handed over to stays
  /// reachable, since there is no process of its own to wait on.
  private var reattachTask: Task<Void, any Error>? = nil
  private var isAwaitingReattachTask = false
  private var lastClosedChannelNumber: Int? = nil
  private var channelClosures = [(number: Int, continuation: CheckedContinuation<Void, Never>)]()

  init(
    initialState: State,
    placement: MainWindowController.Placement,
    workingDirectory: URL? = nil,
    invocation: Neovim.Invocation? = nil,
  ) {
    initialFont = initialState.font
    var configuration = Neovim.Configuration.bundled
    configuration.invocation = invocation
    configuration.background = { Self.background }
    let neovim = Neovim(workingDirectory: workingDirectory, configuration: configuration)
    neovim.api.handleRequests(with: Clipboard.handle)
    self.neovim = neovim
    store = Store(api: neovim.api, initialState: initialState)
    windowController = MainWindowController(
      store: store,
      minOuterGridSize: .init(columnsCount: 80, rowsCount: 24),
    )
    windowController.onBecameKey = { [unowned self] in
      delegate?.sessionDidBecomeKey(self)
    }
    windowController.onCloseRequested = { [unowned self] in
      delegate?.sessionWindowShouldClose(self)
    }
    windowController.showInitialWindow(
      outerGridSize: Neovim.initialOuterGridSize,
      font: initialState.font,
      placement: placement,
    )
  }

  func start() {
    setupBindings()
    keyboardLayoutObserver = NotificationCenter.default.addObserver(
      forName: KeyboardLayout.didChange,
      object: nil,
      queue: .main,
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.applyLangmapIfNeeded()
      }
    }
    appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
      MainActor.assumeIsolated {
        self?.reportBackground()
      }
    }
    runTask = Task { @MainActor [weak self] in
      await self?.runNeovim()
    }
  }

  func render() {
    renderChildren(windowController)
  }

  func open(_ request: OpenRequest) {
    showWindow()
    pendingOpenRequests.append(request)
    openPendingRequests()
  }

  func showWindow() {
    windowController.showWindow()
  }

  /// Neovim may ask about unsaved changes, which only the window shows. The
  /// session ends once it exits.
  func quit() {
    guard isNeovimAttached else {
      return
    }
    showWindow()
    store.api.nimbFast(method: "quit_all")
  }

  func setApplicationActive(_ isActive: Bool) {
    store.dispatch(Actions.SetApplicationActive(value: isActive))
  }

  /// After VimEnter, once the plugins that may draw the command line are known.
  func applyCommandLineSetting() {
    let isFloating = UserDefaults.standard.isCommandLineFloating
    guard isNeovimAttached, isVimEntered, isFloating != isCommandLineFloating else {
      return
    }
    isCommandLineFloating = isFloating
    guard isFloating else {
      store.api.setCommandLineExternal(false)
      return
    }
    Task {
      do {
        if try await store.api.allowsExternalCommandLine(), isCommandLineFloating {
          store.api.setCommandLineExternal(true)
        }
      } catch {
        logger.error("Could not float the command line: \(error)")
      }
    }
  }

  /// Drives FocusGained and FocusLost, which Neovim fires only when told. Only
  /// the key window's Neovim has focus.
  private func reportFocus() {
    guard isNeovimAttached, let state = renderContext?.state else {
      return
    }
    let isFocused = state.isApplicationActive && state.isWindowKey
    guard isFocused != reportedFocus else {
      return
    }
    reportedFocus = isFocused
    store.api.fastCall(APIFunctions.NvimUISetFocus(gained: isFocused))
  }

  private func reportBackground() {
    guard isNeovimAttached else {
      return
    }
    store.api.setBackground(Self.background)
  }

  /// After VimEnter, so a 'langmap' the user's config set is there to keep.
  private func applyLangmapIfNeeded() {
    let langmap = KeyboardLayout.langmap
    guard isNeovimAttached, isVimEntered, langmap != appliedLangmap else {
      return
    }
    appliedLangmap = langmap
    store.api.nimbFast(method: "set_langmap", parameters: [.string(langmap)])
  }

  private func reportCommandLinePosition(state: State) {
    let position = state.rawOptions[UIOption.extCmdline.rawValue] == .boolean(true) ? state.commandLinePosition : nil
    guard isNeovimAttached, position != reportedCommandLinePosition else {
      return
    }
    reportedCommandLinePosition = position
    store.api.setCommandLinePosition(position)
  }

  /// Gives new messages the time Neovim's own message window does.
  private func expireMessages(state: State) {
    let number = state.lastMessageNumber
    guard number != lastMessageNumber else {
      return
    }
    lastMessageNumber = number
    Task { [store] in
      try? await Task.sleep(for: .seconds(4))
      store.dispatch(Actions.ExpireMessages(through: number))
    }
  }

  /// A task that ends without saying so, as one whose plugin failed does,
  /// would show forever.
  private func expireProgress(state: State) {
    progressExpiryTask?.cancel()
    progressExpiryTask = nil
    guard state.progress != nil else {
      return
    }
    progressExpiryTask = Task { [store] in
      guard await (try? Task.sleep(for: .seconds(30))) != nil else {
        return
      }
      store.dispatch(Actions.ClearProgress())
    }
  }

  private func openPendingRequests() {
    guard isNeovimAttached, isVimEntered else {
      return
    }
    for request in pendingOpenRequests {
      store.api.open(request)
    }
    pendingOpenRequests.removeAll()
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
      store.dispatch(Actions.SetCursorBlinkingPhase(value: true))
      return
    }

    // Even when this state shows it on: a hide the cancelled cycle dispatched
    // may still be queued, and this one lands after it.
    store.dispatch(Actions.SetCursorBlinkingPhase(value: true))
    cursorBlinkTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(blinkWait))
        while true {
          self?.store.dispatch(Actions.SetCursorBlinkingPhase(value: false))
          try await Task.sleep(for: .milliseconds(blinkOff))
          self?.store.dispatch(Actions.SetCursorBlinkingPhase(value: true))
          try await Task.sleep(for: .milliseconds(blinkOn))
        }
      } catch {
        // Cancelled by the next restart, which shows the cursor itself.
      }
    }
  }

  /// 'guifont', 'guifontwide' and 'linespace' together, so a batch changing
  /// several ends in one font rather than one undoing another.
  private func applyFontOptionsIfNeeded(state: State) {
    // Before startup ends these are Neovim's defaults, which would show for a
    // frame before the config replaces them.
    guard state.isVimEntered else {
      return
    }
    var font = state.latestFont
    if case let .string(guifont)? = state.rawOptions["guifont"], guifont != appliedGuifont {
      appliedGuifont = guifont
      if guifont == "*" {
        delegate?.sessionDidRequestFontPanel(self)
        return
      }
      if let resolved = resolve(guifont, defaultSize: state.latestFont.appKit().pointSize) {
        font = Font(resolved)
        UserDefaults.standard.set(guifont, forKey: "lastGuifont")
      }
    }
    font = font.withWide(
      state.rawOptions["guifontwide"]?.string.flatMap { resolve($0, defaultSize: font.appKit().pointSize) },
    )
    if case let .integer(lineSpace)? = state.rawOptions["linespace"] {
      font = font.withLineSpace(Double(lineSpace))
    } else {
      font = font.withLineSpace(state.latestFont.lineSpace)
    }
    font = font.withLigaturesEnabled(UserDefaults.standard.isLigaturesEnabled)
    if font != state.latestFont {
      apply(font: font, state: state)
    }
  }

  /// The first font of an option's list that is installed.
  private func resolve(_ guifont: String, defaultSize: Double) -> NSFont? {
    Font.parseGuifont(guifont)
      .lazy
      .compactMap { NSFont(name: $0.name, size: $0.size ?? defaultSize) }
      .first
  }

  private func apply(font: Font, state: State) {
    guard
      let outerGrid = state.outerGrid,
      let outerGridSize = windowController.fittingOuterGridSize(font: font),
      outerGridSize != outerGrid.size || !state.pendingFonts.isEmpty
    else {
      store.dispatch(Actions.SetFont(value: font))
      return
    }
    Task {
      await store.dispatchAndWait(Actions.SetFontOnResize(value: font, outerGridSize: outerGridSize))
      windowController.requestOuterGridSize(outerGridSize)
      // Neovim may clamp or postpone the resize; the font should not wait on it.
      try? await Task.sleep(for: .milliseconds(500))
      store.dispatch(Actions.ApplyPendingFont(value: font))
    }
  }

  /// Called from the main actor already, so it renders inline rather than in a
  /// task that could paint out of order with the next frame's.
  private func render(state: State, updates: State.Updates, redrawReceivedAt: TimeInterval?) {
    guard !isEnded else {
      return
    }
    var needsFocusReport = updates.isWindowKeyUpdated || updates.isApplicationActiveUpdated
    if !isNeovimAttached {
      // Updates only start once the UI is attached, so the first one is the
      // signal that API calls will be answered.
      isNeovimAttached = true
      needsFocusReport = true
      // It may have changed since Neovim was started with it.
      reportBackground()
    }
    if isVimEntered != state.isVimEntered {
      isVimEntered = state.isVimEntered
      isCommandLineFloating = false
      openPendingRequests()
    }
    applyLangmapIfNeeded()
    applyCommandLineSetting()
    reportCommandLinePosition(state: state)
    expireMessages(state: state)
    if updates.isProgressUpdated {
      expireProgress(state: state)
    }
    if let messageHistory = updates.messageHistory {
      store.api.showMessageHistory(messageHistory)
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
    if needsFocusReport {
      reportFocus()
    }
    delegate?.sessionDidRender(self)
    renderStats.frameCompleted()
  }

  private func reattach(_ pendingReattach: State.PendingReattach) {
    let store = store
    let outerGridSize = renderContext?.state.outerGrid?.size
    appliedGuifont = nil
    reportedFocus = nil
    appliedLangmap = nil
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

  private func runNeovim() async {
    var isRestart = false
    var restartOuterGridSize: IntegerSize? = nil

    while true {
      do {
        var termination =
          if isRestart {
            try await neovim.restart(outerGridSize: restartOuterGridSize)
          } else {
            try await neovim.bootstrap(
              outerGridSize: windowController.fittingOuterGridSize(font: initialFont),
            )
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
          end()
          return
        }

        guard await recoveryChoice(termination: termination) == .restart else {
          end()
          return
        }
      } catch {
        isNeovimAttached = false
        isVimEntered = false
        logger.error("Could not start Neovim: \(dumped(error))")
        guard await recoveryChoice(startupError: error) == .restart else {
          end()
          return
        }
      }

      cursorBlinkTask?.cancel()
      cursorBlinkTask = nil
      appliedGuifont = nil
      reportedFocus = nil
      appliedLangmap = nil
      restartOuterGridSize = renderContext?.state.outerGrid?.size
      await store.dispatchAndWait(Actions.ResetState(initialState: restartState()))
      isRestart = true
    }
  }

  private func end() {
    guard !isEnded else {
      return
    }
    isEnded = true
    if let keyboardLayoutObserver {
      NotificationCenter.default.removeObserver(keyboardLayoutObserver)
    }
    appearanceObservation = nil
    for task in [alertsTask, notifiesTask, settingsRequestsTask, newWindowRequestsTask, updatesTask, cursorBlinkTask, progressExpiryTask] {
      task?.cancel()
    }
    windowController.close()
    delegate?.sessionDidEnd(self)
  }

  private func restartState() -> State {
    State(
      debug: UserDefaults.standard.debug,
      font: renderContext?.state.font ?? .init(),
      isApplicationActive: NSApplication.shared.isActive,
      isWindowKey: windowController.window?.isKeyWindow == true,
      messagesCorner: UserDefaults.standard.messagesCorner,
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
      details = dumped(startupError)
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
    alert.addButton(withTitle: delegate?.isOnlySession(self) == false ? "Close Window" : "Quit Nimb")

    let response: NSApplication.ModalResponse =
      if let window = windowController.window, window.isVisible {
        await withCheckedContinuation { continuation in
          alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
      } else {
        alert.runModal()
      }
    return response == .alertFirstButtonReturn ? .restart : .close
  }

  private func setupBindings() {
    let store = store
    alertsTask = Task { [weak self] in
      do {
        for await alert in store.alerts {
          try Task.checkCancellation()

          await self?.show(alert: alert)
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
        guard let self else {
          return
        }
        delegate?.session(self, didRequestSettingsTab: tab)
      }
    }
    newWindowRequestsTask = Task { [weak self] in
      for await _ in store.newWindowRequests {
        guard let self else {
          return
        }
        delegate?.sessionDidRequestNewWindow(self)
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
              windowController.saveWindowGeometry(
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
          for: windowController.window!,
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

            try! dumped(error).data(using: .utf8)!.write(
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
    windowController.showWindow()
    await appKitAlert.beginSheetModal(for: windowController.window!)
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
    Task {
      let center = UNUserNotificationCenter.current()
      do {
        if try await center.requestAuthorization(options: [.alert, .sound]) {
          try await center.add(request)
        }
      } catch {
        logger.error("Could not post a notification: \(error)")
      }
    }
  }
}
