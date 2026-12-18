// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import NimbState

final class TablineView: NSVisualEffectView, Rendering {
  private static let trafficLightsTrailing: CGFloat = 76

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

  private let store: Store
  private let modeView = TablineModeView()
  private var modeViewLeadingConstraint: NSLayoutConstraint! = nil
  private let buffersScrollView = FadingScrollView()
  private let buffersStackView = NSStackView(views: [])
  private let tabsControl = NSSegmentedControl()
  private let titleTextField = NSTextField(labelWithString: "")
  private let documentIconView = TablineDocumentIconView()
  private lazy var titleStackView = NSStackView(views: [documentIconView, titleTextField])

  init(store: Store) {
    self.store = store
    super.init(frame: .zero)

    material = .titlebar
    blendingMode = .withinWindow
    (self as NSVisualEffectView).state = .followsWindowActiveState

    addSubview(modeView)
    modeViewLeadingConstraint = modeView.leading(to: self, offset: Self.trafficLightsTrailing)
    modeView.centerY(to: self)

    buffersScrollView.automaticallyAdjustsContentInsets = false
    buffersScrollView.hasHorizontalScroller = false
    buffersScrollView.horizontalScrollElasticity = .none
    buffersScrollView.verticalScrollElasticity = .none
    buffersScrollView.drawsBackground = false
    buffersScrollView.isVerticalContentSizeConstraintActive = false
    addSubview(buffersScrollView)
    buffersScrollView.leadingToTrailing(of: modeView, offset: 6)
    buffersScrollView.top(to: self)
    buffersScrollView.bottom(to: self)
    buffersScrollView.widthToSuperview(nil, multiplier: 0.5, relation: .equalOrLess)
    buffersScrollView.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    buffersScrollView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    buffersStackView.orientation = .horizontal
    buffersStackView.alignment = .centerY
    buffersStackView.spacing = 2
    buffersScrollView.documentView = buffersStackView
    buffersStackView.height(to: buffersScrollView)
    buffersStackView.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    buffersScrollView.width(to: buffersStackView, priority: .init(rawValue: 500))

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
    tabsControl.trailing(to: self, offset: -10)
    tabsControl.centerY(to: self)
    tabsControl.widthToSuperview(nil, multiplier: 0.3, relation: .equalOrLess)

    titleStackView.orientation = .horizontal
    titleStackView.alignment = .centerY
    titleStackView.spacing = 5
    addSubview(titleStackView)
    titleStackView.centerX(to: self, priority: .init(rawValue: 100))
    titleStackView.centerY(to: self)
    titleStackView.leadingToTrailing(of: buffersScrollView, offset: 10, relation: .equalOrGreater)
    titleStackView.trailingToLeading(of: tabsControl, offset: -10, relation: .equalOrLess)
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
    modeViewLeadingConstraint.constant = max(Self.trafficLightsTrailing, buttonFrame.maxX + 14)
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

    if updates.isWindowKeyUpdated {
      modeView.isActive = state.isWindowKey
      documentIconView.alphaValue = state.isWindowKey ? 1 : 0.5
      tabsControl.isEnabled = state.isWindowKey
      for case let itemView as TablineItemView in buffersStackView.arrangedSubviews {
        itemView.isActive = state.isWindowKey
      }
    }

    if updates.tabline.isBuffersUpdated {
      reloadBuffers()
    } else if updates.tabline.isSelectedBufferUpdated, let tabline = state.tabline {
      for (buffer, view) in zip(tabline.buffers, buffersStackView.arrangedSubviews) {
        let itemView = view as! TablineItemView
        itemView.isSelected = buffer.id == tabline.currentBufferID
        if itemView.isSelected {
          scrollToVisible(itemView)
        }
      }
    }

    if
      updates.tabline.isTabpagesUpdated
      || updates.tabline.isTabpagesContentUpdated
      || updates.tabline.isSelectedTabpageUpdated
    {
      reloadTabpages()
    }
  }

  private func reloadBuffers() {
    buffersStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }

    guard let tabline = state.tabline else {
      return
    }

    for buffer in tabline.buffers {
      let itemView = TablineItemView(bufferName: buffer.name)
      itemView.isActive = state.isWindowKey
      itemView.isSelected = buffer.id == tabline.currentBufferID
      itemView.clicked = { [store] in
        store.api.fastCall(APIFunctions.NvimSetCurrentBuf(bufferID: buffer.id))
      }
      buffersStackView.addArrangedSubview(itemView)
      if itemView.isSelected {
        scrollToVisible(itemView)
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

  private func scrollToVisible(_ itemView: NSView) {
    DispatchQueue.main.async { [buffersScrollView] in
      buffersScrollView.layoutSubtreeIfNeeded()
      buffersScrollView.contentView.scrollToVisible(
        itemView.frame.insetBy(dx: -FadingScrollView.fadeWidth, dy: 0),
      )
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

/// Fades out the ends that have more content scrolled past them.
private final class FadingScrollView: NSScrollView {
  static let fadeWidth: CGFloat = 24

  private let fadeMask = CAGradientLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    fadeMask.startPoint = .init(x: 0, y: 0.5)
    fadeMask.endPoint = .init(x: 1, y: 0.5)
    layer!.mask = fadeMask
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    updateFade()
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    updateFade()
  }

  private func updateFade() {
    let visibleRect = contentView.bounds
    let documentWidth = documentView?.frame.width ?? 0
    let fadesLeading = visibleRect.minX > 0.5
    let fadesTrailing = visibleRect.maxX < documentWidth - 0.5
    let fraction = bounds.width > 0 ? min(0.5, Self.fadeWidth / bounds.width) : 0

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = bounds
    fadeMask.colors = [
      fadesLeading ? NSColor.clear.cgColor : NSColor.black.cgColor,
      NSColor.black.cgColor,
      NSColor.black.cgColor,
      fadesTrailing ? NSColor.clear.cgColor : NSColor.black.cgColor,
    ]
    fadeMask.locations = [0, fraction, 1 - fraction, 1].map { NSNumber(value: $0) }
    CATransaction.commit()
  }
}
