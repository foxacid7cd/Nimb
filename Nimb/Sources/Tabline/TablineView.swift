// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

final class TablineView: NSVisualEffectView, Rendering {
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
  private let tabsControl = NSSegmentedControl()
  private let titleTextField = NSTextField(labelWithString: "")
  private let documentIconView = TablineDocumentIconView()
  private let statusTextField = NSTextField(labelWithString: "")
  private lazy var titleStackView = NSStackView(views: [documentIconView, titleTextField])

  init(store: Store) {
    self.store = store
    super.init(frame: .zero)

    material = .titlebar
    blendingMode = .withinWindow
    (self as NSVisualEffectView).state = .followsWindowActiveState

    addSubview(modeView)
    modeViewLeadingConstraint = modeView.leading(to: self, offset: trafficLightsTrailing)
    modeView.centerY(to: self)

    bufferButton.isHidden = true
    bufferButton.clicked = { [weak self] in self?.toggleBufferList() }
    addSubview(bufferButton)
    bufferButton.leadingToTrailing(of: modeView, offset: 6)
    bufferButton.centerY(to: self)
    bufferButton.widthToSuperview(nil, multiplier: 0.4, relation: .equalOrLess)
    bufferButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    bufferButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    tabsControl.controlSize = .small
    tabsControl.segmentStyle = .automatic
    tabsControl.trackingMode = .selectOne
    tabsControl.font = .monospacedDigitSystemFont(
      ofSize: NSFont.systemFontSize(for: .small),
      weight: .medium,
    )
    tabsControl.target = self
    tabsControl.action = #selector(tabSelected)
    tabsControl.isHidden = true
    addSubview(tabsControl)
    tabsControl.trailing(to: self, offset: -Self.edgeInset)
    tabsControl.centerY(to: self)
    tabsControl.widthToSuperview(nil, multiplier: 0.3, relation: .equalOrLess)

    statusTextField.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
    statusTextField.textColor = .secondaryLabelColor
    statusTextField.lineBreakMode = .byTruncatingTail
    addSubview(statusTextField)
    statusTextField.trailingToLeading(of: tabsControl, offset: -10)
    statusTextField.centerY(to: self)
    statusTextField.widthToSuperview(nil, multiplier: 0.3, relation: .equalOrLess)

    titleStackView.orientation = .horizontal
    titleStackView.alignment = .centerY
    titleStackView.spacing = 5
    addSubview(titleStackView)
    titleStackView.centerX(to: self, priority: .init(rawValue: 100))
    titleStackView.centerY(to: self)
    titleStackView.leadingToTrailing(of: bufferButton, offset: 10, relation: .equalOrGreater)
    titleStackView.trailingToLeading(of: statusTextField, offset: -10, relation: .equalOrLess)
    titleTextField.lineBreakMode = .byTruncatingTail
    titleTextField.setContentHuggingPriority(.init(rawValue: 100), for: .horizontal)
    titleTextField.setContentCompressionResistancePriority(.init(rawValue: 400), for: .horizontal)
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
    if
      event.modifierFlags.contains(.command),
      documentIconView.url != nil,
      titleStackView.frame.contains(convert(event.locationInWindow, from: nil))
    {
      documentIconView.showPathMenu(with: event)
      return
    }
    window?.performDrag(with: event)
  }

  func render() {
    guard isRendered else {
      return
    }

    if updates.isTitleUpdated || updates.isDocumentUpdated || updates.isWindowKeyUpdated {
      let title = state.title.flatMap { $0.isEmpty ? nil : $0 }
        ?? state.documentURL.map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) }
      titleTextField.attributedStringValue = .init(
        string: title ?? "",
        attributes: [
          .foregroundColor: state.isWindowKey ? NSColor.labelColor : NSColor.tertiaryLabelColor,
          .font: NSFont.titleBarFont(ofSize: NSFont.systemFontSize),
        ],
      )
    }

    if updates.isDocumentUpdated {
      documentIconView.url = state.documentURL
    }

    if updates.isModeUpdated {
      modeView.mode = state.mode?.name
    }

    if updates.isStatusUpdated {
      statusTextField.stringValue = state.status
    }

    if updates.isWindowKeyUpdated {
      modeView.isActive = state.isWindowKey
      documentIconView.alphaValue = state.isWindowKey ? 1 : 0.5
      tabsControl.isEnabled = state.isWindowKey
      bufferButton.isActive = state.isWindowKey || bufferListPopover != nil
    }

    if updates.tabline.isBuffersUpdated || updates.tabline.isSelectedBufferUpdated {
      reloadBuffers()
    }

    if
      updates.tabline.isTabpagesUpdated
      || updates.tabline.isTabpagesContentUpdated
      || updates.tabline.isSelectedTabpageUpdated
    {
      reloadTabpages()
    }
  }

  private func updateModeViewLeading() {
    modeViewLeadingConstraint.constant = areTrafficLightsShown ? trafficLightsTrailing : Self.edgeInset
  }

  private func reloadBuffers() {
    guard let tabline = state.tabline, !tabline.buffers.isEmpty else {
      bufferButton.isHidden = true
      bufferListPopover?.close()
      return
    }
    bufferButton.isHidden = false
    if tabline.buffers.contains(where: { $0.id == tabline.currentBufferID }) {
      unlistedBuffer = nil
    } else if unlistedBuffer?.id != tabline.currentBufferID {
      fetchUnlistedBuffer(tabline.currentBufferID)
    }
    let buffers = shownBuffers(of: tabline)
    // Keeps the last name while an unlisted buffer's is on its way.
    if let current = buffers.first(where: { $0.id == tabline.currentBufferID }) {
      bufferButton.buffer = current
    }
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

  private func reloadTabpages() {
    guard let tabline = state.tabline, tabline.tabpages.count > 1 else {
      tabsControl.isHidden = true
      return
    }

    tabsControl.isHidden = false
    tabsControl.segmentCount = tabline.tabpages.count
    for (index, tabpage) in tabline.tabpages.enumerated() {
      tabsControl.setLabel("\(index + 1)", forSegment: index)
      tabsControl.setWidth(22, forSegment: index)
      tabsControl.setToolTip(tabpage.name, forSegment: index)
      if tabpage.id == tabline.currentTabpageID {
        tabsControl.selectedSegment = index
      }
    }
  }

  @objc private func tabSelected() {
    guard
      let tabline = state.tabline,
      tabline.tabpages.indices.contains(tabsControl.selectedSegment)
    else {
      return
    }
    let tabpage = tabline.tabpages[tabsControl.selectedSegment]
    store.api.fastCall(APIFunctions.NvimSetCurrentTabpage(tabpageID: tabpage.id))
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
