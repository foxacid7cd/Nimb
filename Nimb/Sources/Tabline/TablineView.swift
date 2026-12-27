// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

final class TablineView: NSView, Rendering {
  private static let edgeInset: CGFloat = 10

  override var intrinsicContentSize: NSSize {
    .init(width: NSView.noIntrinsicMetric, height: preferredViewHeight)
  }

  var renderContext: RenderContext! = nil

  var preferredViewHeight: CGFloat = 0 {
    didSet {
      if preferredViewHeight != oldValue {
        invalidateIntrinsicContentSize()
      }
    }
  }

  var areTrafficLightsShown = true {
    didSet {
      updateModeViewLeading()
    }
  }

  private let store: Store
  private var trafficLightsTrailing: CGFloat = 76
  private let modeView = TablineModeView()
  private var modeViewLeadingConstraint: NSLayoutConstraint! = nil
  private let bufferButton = TablineItemView()
  private var bufferListPopover: NSPopover? = nil
  private var bufferListClosedAt: CFTimeInterval = 0
  /// The current buffer while it is unlisted, like :help, which the tabline leaves out.
  private var unlistedBuffer: Buffer? = nil
  private var fetchingBufferID: Buffer.ID? = nil
  private let statusTextField = NSTextField(labelWithString: "")

  init(store: Store) {
    self.store = store
    super.init(frame: .zero)

    addSubview(modeView)
    modeViewLeadingConstraint = modeView.leading(to: self, offset: trafficLightsTrailing)
    modeView.centerY(to: self)

    bufferButton.isHidden = true
    bufferButton.clicked = { [weak self] in self?.toggleBufferList() }
    addSubview(bufferButton)

    statusTextField.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
    statusTextField.textColor = .secondaryLabelColor
    statusTextField.lineBreakMode = .byTruncatingTail
    addSubview(statusTextField)
    statusTextField.trailing(to: self, offset: -Self.edgeInset)
    statusTextField.centerY(to: self)
    statusTextField.widthToSuperview(nil, multiplier: 0.3, relation: .equalOrLess)

    bufferButton.centerX(to: self, priority: .init(rawValue: 100))
    bufferButton.centerY(to: self)
    bufferButton.widthToSuperview(nil, multiplier: 0.5, relation: .equalOrLess)
    bufferButton.leadingToTrailing(of: modeView, offset: 10, relation: .equalOrGreater)
    bufferButton.trailingToLeading(of: statusTextField, offset: -10, relation: .equalOrLess)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    guard let zoomButton = window?.standardWindowButton(.zoomButton) else {
      return
    }
    let buttonFrame = zoomButton.convert(zoomButton.bounds, to: self)
    trafficLightsTrailing = max(trafficLightsTrailing, buttonFrame.maxX + 14)
    updateModeViewLeading()
  }

  /// Anything reaching here is empty title bar, which drags the window.
  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }

  func render() {
    guard isRendered else {
      return
    }

    if updates.isModeUpdated {
      modeView.mode = state.mode?.name
    }

    if updates.isStatusUpdated {
      statusTextField.stringValue = state.status
    }

    if updates.isWindowKeyUpdated {
      modeView.isActive = state.isWindowKey
      statusTextField.textColor = state.isWindowKey ? .secondaryLabelColor : .tertiaryLabelColor
      bufferButton.isActive = state.isWindowKey || bufferListPopover != nil
    }

    if updates.tabline.isBuffersUpdated || updates.tabline.isSelectedBufferUpdated || updates.isDocumentUpdated {
      reloadBuffers()
    }
  }

  func isOverBufferButton(_ point: NSPoint) -> Bool {
    !bufferButton.isHidden && bufferButton.frame.contains(point)
  }

  private func updateModeViewLeading() {
    modeViewLeadingConstraint.constant = areTrafficLightsShown ? trafficLightsTrailing : Self.edgeInset
  }

  private func reloadBuffers() {
    guard let tabline = state.tabline else {
      bufferButton.isHidden = true
      bufferListPopover?.close()
      return
    }
    if tabline.buffers.contains(where: { $0.id == tabline.currentBufferID }) {
      unlistedBuffer = nil
    } else if unlistedBuffer?.id != tabline.currentBufferID {
      fetchUnlistedBuffer(tabline.currentBufferID)
    }
    let buffers = shownBuffers(of: tabline)
    // Keeps the last name while an unlisted buffer's is on its way.
    if let current = buffers.first(where: { $0.id == tabline.currentBufferID }) {
      // The document can be a frame behind the buffer, or ahead of it.
      let documentURL = state.documentURL.flatMap { $0.lastPathComponent == current.displayName ? $0 : nil }
      bufferButton.show(current, documentURL: documentURL)
    }
    bufferButton.isHidden = bufferButton.buffer == nil
    (bufferListPopover?.contentViewController as? BufferListViewController)?
      .update(buffers: buffers, currentBufferID: tabline.currentBufferID)
  }

  private func shownBuffers(of tabline: Tabline) -> [Buffer] {
    guard let unlistedBuffer, unlistedBuffer.id == tabline.currentBufferID else {
      return tabline.buffers
    }
    return [unlistedBuffer] + tabline.buffers
  }

  private func fetchUnlistedBuffer(_ bufferID: Buffer.ID) {
    guard fetchingBufferID != bufferID else {
      return
    }
    fetchingBufferID = bufferID
    Task { @MainActor [weak self, store] in
      let name = try? await store.api.call(APIFunctions.NvimBufGetName(bufferID: bufferID))
      guard let self, fetchingBufferID == bufferID else {
        return
      }
      fetchingBufferID = nil
      guard let name, state.tabline?.currentBufferID == bufferID else {
        return
      }
      unlistedBuffer = .init(id: bufferID, name: name)
      reloadBuffers()
    }
  }

  private func toggleBufferList() {
    if let bufferListPopover {
      bufferListPopover.performClose(nil)
      return
    }
    // The click that closed the popover by landing here shouldn't reopen it.
    guard CACurrentMediaTime() - bufferListClosedAt > 0.3, let tabline = state.tabline else {
      return
    }

    let controller = BufferListViewController()
    controller.update(buffers: shownBuffers(of: tabline), currentBufferID: tabline.currentBufferID)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.animates = true
    popover.contentViewController = controller
    popover.delegate = self
    controller.selected = { [store, weak popover] buffer in
      store.api.fastCall(APIFunctions.NvimSetCurrentBuf(bufferID: buffer.id))
      popover?.performClose(nil)
    }
    controller.closed = { [weak self, weak popover] buffer in
      self?.close(buffer, popover: popover)
    }
    controller.dismissed = { [weak popover] in
      popover?.performClose(nil)
    }
    bufferListPopover = popover
    bufferButton.isSelected = true
    popover.show(relativeTo: bufferButton.bounds, of: bufferButton, preferredEdge: .minY)
  }

  /// Closes an unmodified buffer at once; for a modified one, hands over to
  /// Neovim's own prompt, which needs the keyboard back.
  private func close(_ buffer: Buffer, popover: NSPopover?) {
    let call = APIFunctions.NvimExecLua(
      code: """
      local buffer = ...
      if vim.bo[buffer].modified then
        return false
      end
      vim.cmd.bdelete(buffer)
      return true
      """,
      args: [.ext(type: References.Buffer.type, data: buffer.id.data)],
    )
    Task { @MainActor [store] in
      do {
        guard case .boolean(false) = try await store.api.call(call) else {
          return
        }
        popover?.performClose(nil)
        store.api.fastCall(APIFunctions.NvimExecLua(
          code: "vim.cmd('confirm bdelete ' .. ...)",
          args: [.ext(type: References.Buffer.type, data: buffer.id.data)],
        ))
      } catch {
        logger.error("Could not close a buffer: \(error)")
      }
    }
  }
}

extension TablineView: NSPopoverDelegate {
  func popoverDidClose(_: Notification) {
    bufferListPopover = nil
    bufferListClosedAt = CACurrentMediaTime()
    bufferButton.isSelected = false
    bufferButton.isActive = state.isWindowKey
  }
}
