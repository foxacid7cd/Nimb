// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState
import Synchronization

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
  /// By the application's appearance, since a window's own follows the colorscheme.
  private static var background: Neovim.Background {
    NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
  }

  /// In the colorscheme's last background, so a window does not change colour
  /// once Neovim has read its config.
  private static var startingAppearance: Appearance {
    guard let rgb = UserDefaults.standard.lastColorschemeBackground(for: background) else {
      return .init()
    }
    return .init(defaultBackgroundColor: .init(rgb: rgb))
  }

  var renderContext: RenderContext! = nil
  weak var delegate: EditorSessionDelegate? = nil

  let store: Store
  let windowController: MainWindowController

  private let neovim: Neovim
  private let initialFont: Font
  private var alertsTask: Task<Void, Never>? = nil
  private var notifiesTask: Task<Void, Never>? = nil
  private var settingsRequestsTask: Task<Void, Never>? = nil
  private var newWindowRequestsTask: Task<Void, Never>? = nil
  private var updatesTask: Task<Void, Never>? = nil
  private var runTask: Task<Void, Never>? = nil

  private nonisolated let pendingStateAndUpdates = Mutex<Store.Update?>(nil)

  private var reports = ServerReports()
  private var isEnded = false

  /// Handed over by Launch Services, held until startup has run the user's
  /// config: the first ones arrive before the process has even been spawned.
  private var pendingOpenRequests = [OpenRequest]()
  private var lastMessageNumber = 0
  private var keyboardLayoutObserver: NSObjectProtocol? = nil
  private var appearanceObservation: NSKeyValueObservation? = nil

  private var cursorBlinkTask: Task<Void, Never>? = nil
  private var textBlinkTask: Task<Void, Never>? = nil
  private var progressExpiryTask: Task<Void, Never>? = nil

  /// Runs while the server `:restart` or `:connect` handed over to stays
  /// reachable, since there is no process of its own to wait on.
  private var reattachTask: Task<Bool, any Error>? = nil
  private var isAwaitingReattachTask = false
  private var lastClosedChannelNumber: Int? = nil
  private var channelClosures = [(number: Int, continuation: CheckedContinuation<Void, Never>)]()

  var isNeovimAttached: Bool {
    reports.isAttached
  }

  init(
    initialState: State,
    placement: MainWindowController.Placement,
    workingDirectory: URL? = nil,
    invocation: Neovim.Invocation? = nil,
  ) {
    var initialState = initialState
    initialState.appearance = Self.startingAppearance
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
    windowController.onDisplayScaleChanged = { [unowned self] in
      if let state = renderContext?.state {
        applyFontOptionsIfNeeded(state: state)
      }
    }
    windowController.showInitialWindow(
      outerGridSize: Neovim.initialOuterGridSize,
      font: initialState.font,
      appearance: initialState.appearance,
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
        self?.reportChanges()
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

  /// For what changes without a frame: the settings and the keyboard layout.
  func reportChanges() {
    if let state = renderContext?.state {
      reportChanges(in: state)
    }
  }

  private func reportChanges(in state: State) {
    let due = reports.due(
      in: state,
      langmap: KeyboardLayout.langmap,
      isCommandLineFloating: UserDefaults.standard.isCommandLineFloating,
    )
    for report in due {
      switch report {
      case .background:
        reportBackground()
      case let .langmap(langmap):
        store.api.nimbFast(method: "set_langmap", parameters: [.string(langmap)])
      case let .commandLineFloating(isFloating):
        setCommandLineFloating(isFloating)
      case let .commandLinePosition(position):
        store.api.setCommandLinePosition(position)
      case let .focus(isFocused):
        store.api.fastCall(APIFunctions.NvimUISetFocus(gained: isFocused))
      }
    }
  }

  private func reportBackground() {
    guard isNeovimAttached else {
      return
    }
    store.api.setBackground(Self.background)
  }

  private func setCommandLineFloating(_ isFloating: Bool) {
    guard isFloating else {
      store.api.setCommandLineExternal(false)
      return
    }
    Task {
      do {
        if try await store.api.allowsExternalCommandLine(), reports.isCommandLineFloating {
          store.api.setCommandLineExternal(true)
        }
      } catch {
        logger.error("Could not float the command line: \(error)")
      }
    }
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
    guard reports.isVimEntered else {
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

  /// Runs only while a highlight blinks. Like the cursor, text is steady in a
  /// window not taking keys.
  private func updateTextBlinking(state: State) {
    let isBlinking = state.isWindowKey
      && !state.appearance.highlights.blinkingIDs.isEmpty
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    guard isBlinking != (textBlinkTask != nil) else {
      return
    }
    textBlinkTask?.cancel()
    textBlinkTask = nil
    guard isBlinking else {
      store.dispatch(Actions.SetTextBlinkingPhase(value: true))
      return
    }
    textBlinkTask = Task { [store] in
      var isShown = true
      while true {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else {
          return
        }
        isShown.toggle()
        store.dispatch(Actions.SetTextBlinkingPhase(value: isShown))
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
    if let guifont = reports.newGuifont(in: state) {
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
    font = font
      .withDisplayScale(windowController.displayScale)
      .withLigaturesEnabled(UserDefaults.standard.isLigaturesEnabled)
      .withThinStrokes(UserDefaults.standard.thinStrokes)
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
    reports.follow(state, updates: updates)
    openPendingRequests()
    reportChanges(in: state)
    expireMessages(state: state)
    if updates.isAppearanceUpdated, state.appearance.defaultBackgroundColor.alpha > 0 {
      UserDefaults.standard.setLastColorschemeBackground(state.appearance.defaultBackgroundColor.rgb, for: Self.background)
    }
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
    if updates.isHighlightsUpdated || updates.isWindowKeyUpdated {
      updateTextBlinking(state: state)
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
    delegate?.sessionDidRender(self)
    renderStats.frameCompleted()
  }

  /// The task's value is false when there was no server to move to.
  private func reattach(_ pendingReattach: State.PendingReattach) {
    let store = store
    let oldChannelNumber = neovim.channelNumber
    neovim.prepareForReattach()
    reattachTask?.cancel()
    reattachTask = Task {
      // The old server may still refuse to quit, and stays in use then.
      await closure(ofChannel: oldChannelNumber)
      guard !Task.isCancelled else {
        return false
      }
      do {
        let restartState = restartState()
        let channelNumber = try await neovim.reattach(
          to: pendingReattach.address,
          channelConfig: pendingReattach.channelConfig,
          outerGridSize: renderContext?.state.outerGrid?.size,
          onConnect: { await store.dispatchAndWait(Actions.ResetState(initialState: restartState)) },
        )
        await closure(ofChannel: channelNumber)
        return true
      } catch let error as SocketChannel.ConnectionFailure where pendingReattach.isRestart {
        logger.info("No server to restart into: \(dumped(error))")
        return false
      } catch {
        // Awaited, the failure goes to runNeovim's recovery prompt instead.
        guard isAwaitingReattachTask else {
          await show(alert: .init(error))
          return false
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
          guard try await reattachTask.value else {
            break
          }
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

        reports = .init()
        if termination.reason == .exit, termination.status == 0 {
          end()
          return
        }

        guard await recoveryChoice(termination: termination) == .restart else {
          end()
          return
        }
      } catch {
        reports = .init()
        logger.error("Could not start Neovim: \(dumped(error))")
        guard await recoveryChoice(startupError: error) == .restart else {
          end()
          return
        }
      }

      cursorBlinkTask?.cancel()
      cursorBlinkTask = nil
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
    for task in [alertsTask, notifiesTask, settingsRequestsTask, newWindowRequestsTask, updatesTask, cursorBlinkTask, textBlinkTask, progressExpiryTask] {
      task?.cancel()
    }
    windowController.close()
    delegate?.sessionDidEnd(self)
  }

  private func restartState() -> State {
    State(
      debug: UserDefaults.standard.debug,
      font: renderContext?.state.font ?? .init(),
      appearance: Self.startingAppearance,
      isApplicationActive: NSApplication.shared.isActive,
      isWindowKey: windowController.window?.isKeyWindow == true,
      messagesCorner: UserDefaults.standard.messagesCorner,
    )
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
}
