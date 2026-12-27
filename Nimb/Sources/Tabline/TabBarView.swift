// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

/// Neovim's tab pages below the title bar, in the look of the tab bar native
/// windows have.
final class TabBarView: NSView, Rendering {
  private struct Drag {
    var id: Tabpage.ID
    /// Where in the tab the pointer holds it.
    var grabX: CGFloat
    var x: CGFloat
  }

  static let height: CGFloat = 36

  private static let trackHeight: CGFloat = 28
  private static let sideInset: CGFloat = 8
  private static let fadeWidth: CGFloat = 36

  var renderContext: RenderContext! = nil

  private let store: Store
  private let trackView = TabTrackView()
  /// Masked, so tabs fade out where more of them scroll past the edge.
  private let maskedView = NSView()
  private let fadeMask = CAGradientLayer()
  private let scrollView = TabScrollView()
  private let contentView = NSView()
  private var tabViews = [Tabpage.ID: TabView]()
  private var separatorViews = [TabSeparatorView]()
  /// As shown, which a drag changes before Neovim does.
  private var order = [Tabpage.ID]()
  private var pressLocation = CGPoint.zero
  private var drag: Drag? = nil

  /// Neovim's 'showtabline' default: a single tab page needs no row.
  var isShown: Bool {
    isRendered && (state.tabline?.tabpages.count ?? 0) > 1
  }

  private var tabsLayout: TabBarLayout {
    .init(width: scrollView.frame.width, tabsCount: order.count)
  }

  init(store: Store) {
    self.store = store
    super.init(frame: .zero)

    clipsToBounds = true

    addSubview(trackView)

    maskedView.wantsLayer = true
    fadeMask.startPoint = .init(x: 0, y: 0.5)
    fadeMask.endPoint = .init(x: 1, y: 0.5)
    trackView.addSubview(maskedView)

    scrollView.drawsBackground = false
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.verticalScrollElasticity = .none
    scrollView.documentView = contentView
    maskedView.addSubview(scrollView)
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(scrolled),
      name: NSView.boundsDidChangeNotification,
      object: scrollView.contentView,
    )

    setAccessibilityElement(true)
    setAccessibilityRole(.tabGroup)
    setAccessibilityLabel("Tabs")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    trackView.frame = .init(
      x: Self.sideInset,
      y: bounds.maxY - Self.trackHeight,
      width: max(bounds.width - 2 * Self.sideInset, 0),
      height: Self.trackHeight,
    )
    maskedView.frame = trackView.bounds
    scrollView.frame = maskedView.bounds
    layoutTabs()
    scrollToSelectedTab()
  }

  /// Anything reaching here is empty space, which drags the window as the title bar does.
  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }

  override func accessibilityChildren() -> [Any]? {
    order.compactMap { tabViews[$0] }
  }

  func render() {
    guard isRendered else {
      return
    }
    let tabline = updates.tabline
    if tabline.isTabpagesUpdated || tabline.isTabpagesContentUpdated || tabline.isSelectedTabpageUpdated {
      reloadTabs()
    }
    if updates.isWindowKeyUpdated {
      for tabView in tabViews.values {
        tabView.isActive = state.isWindowKey
      }
    }
  }

  func select(_ id: Tabpage.ID) {
    guard id != state.tabline?.currentTabpageID else {
      return
    }
    store.api.fastCall(APIFunctions.NvimSetCurrentTabpage(tabpageID: id))
  }

  /// Leaves unsaved changes to Neovim's own prompt.
  func close(_ id: Tabpage.ID) {
    store.api.fastCall(APIFunctions.NvimExecLua(
      code: """
      local tabpage = ...
      if vim.api.nvim_tabpage_is_valid(tabpage) and #vim.api.nvim_list_tabpages() > 1 then
        vim.cmd("confirm tabclose " .. vim.api.nvim_tabpage_get_number(tabpage))
      end
      """,
      args: [.ext(type: References.Tabpage.type, data: id.data)],
    ))
  }

  func press(_ tabView: TabView, with event: NSEvent) {
    pressLocation = event.locationInWindow
    select(tabView.id)
  }

  func drag(_ tabView: TabView, with event: NSEvent) {
    if drag == nil {
      guard order.count > 1, abs(event.locationInWindow.x - pressLocation.x) > 4 else {
        return
      }
      let grabX = tabView.convert(pressLocation, from: nil).x
      drag = .init(id: tabView.id, grabX: grabX, x: tabView.frame.minX)
      tabView.layer?.zPosition = 1
    }
    guard var drag, drag.id == tabView.id, let index = order.firstIndex(of: drag.id) else {
      return
    }
    tabView.autoscroll(with: event)
    let layout = tabsLayout
    let x = contentView.convert(event.locationInWindow, from: nil).x - drag.grabX
    drag.x = min(max(x, layout.x(at: 0)), layout.x(at: order.count - 1))
    self.drag = drag
    let newIndex = layout.index(nearestTo: drag.x)
    if newIndex != index {
      order.remove(at: index)
      order.insert(drag.id, at: newIndex)
    }
    layoutTabs(isAnimated: newIndex != index)
  }

  func release(_ tabView: TabView) {
    guard let drag, drag.id == tabView.id else {
      return
    }
    self.drag = nil
    tabView.layer?.zPosition = 0
    layoutTabs(isAnimated: true)
    guard
      let index = state.tabline?.tabpages.firstIndex(where: { $0.id == drag.id }),
      let newIndex = order.firstIndex(of: drag.id),
      newIndex != index
    else {
      return
    }
    move(drag.id, from: index, to: newIndex)
  }

  func updateSeparators() {
    for (index, separatorView) in separatorViews.enumerated() {
      let neighbours = [order[index], order[index + 1]].compactMap { tabViews[$0] }
      separatorView.isHidden = drag != nil || neighbours.contains { $0.isSelected || $0.isHovered }
    }
  }

  private func reloadTabs() {
    let tabpages = isShown ? state.tabline?.tabpages ?? [] : []
    let ids = tabpages.map(\.id)
    if Set(ids) != Set(order) {
      drag = nil
    }
    if drag == nil, updates.tabline.isTabpagesUpdated || updates.tabline.isTabpagesContentUpdated {
      order = ids
    }

    for (id, tabView) in tabViews where !ids.contains(id) {
      tabView.removeFromSuperview()
      tabViews[id] = nil
    }
    for (tabpage, label) in zip(tabpages, tabpages.labels) {
      let tabView = tabViews[tabpage.id] ?? makeTabView(tabpage.id)
      tabView.label = label
      tabView.toolTip = tabpage.name
      tabView.isSelected = tabpage.id == state.tabline?.currentTabpageID
    }

    let separatorsCount = max(order.count - 1, 0)
    while separatorViews.count > separatorsCount {
      separatorViews.removeLast().removeFromSuperview()
    }
    while separatorViews.count < separatorsCount {
      let separatorView = TabSeparatorView()
      contentView.addSubview(separatorView, positioned: .below, relativeTo: nil)
      separatorViews.append(separatorView)
    }

    layoutTabs()
    scrollToSelectedTab()
  }

  private func makeTabView(_ id: Tabpage.ID) -> TabView {
    let tabView = TabView(id: id)
    tabView.tabBarView = self
    tabView.isActive = state.isWindowKey
    contentView.addSubview(tabView)
    tabViews[id] = tabView
    return tabView
  }

  private func move(_ id: Tabpage.ID, from index: Int, to newIndex: Int) {
    let call = APIFunctions.NvimExecLua(
      code: """
      local tabpage, position = ...
      vim.api.nvim_set_current_tabpage(tabpage)
      vim.cmd("tabmove " .. position)
      """,
      args: [
        .ext(type: References.Tabpage.type, data: id.data),
        .integer(TabBarLayout.tabmoveArgument(from: index, to: newIndex)),
      ],
    )
    Task { @MainActor [weak self, store] in
      do {
        _ = try await store.api.call(call)
      } catch {
        logger.error("Could not move a tab: \(error)")
        guard let self, drag == nil else {
          return
        }
        order = state.tabline?.tabpages.map(\.id).filter { self.tabViews[$0] != nil } ?? []
        layoutTabs(isAnimated: true)
      }
    }
  }

  private func layoutTabs(isAnimated: Bool = false) {
    let layout = tabsLayout
    contentView.setFrameSize(.init(width: max(layout.contentWidth, scrollView.frame.width), height: Self.trackHeight))
    NSAnimationContext.runAnimationGroup { context in
      context.duration = isAnimated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.2 : 0
      for (index, id) in order.enumerated() {
        guard let tabView = tabViews[id] else {
          continue
        }
        var frame = CGRect(x: layout.x(at: index), y: 2, width: layout.tabWidth, height: Self.trackHeight - 4)
        if let drag, drag.id == id {
          frame.origin.x = drag.x
          tabView.frame = frame
        } else if isAnimated {
          tabView.animator().frame = frame
        } else {
          tabView.frame = frame
        }
      }
    }
    for (index, separatorView) in separatorViews.enumerated() {
      separatorView.frame = .init(x: layout.x(at: index + 1) - layout.spacing, y: 6, width: 1, height: 16)
    }
    updateSeparators()
    updateFade()
  }

  private func scrollToSelectedTab() {
    guard isRendered, drag == nil, let id = state.tabline?.currentTabpageID, let index = order.firstIndex(of: id) else {
      return
    }
    let layout = tabsLayout
    contentView.scrollToVisible(
      CGRect(x: layout.x(at: index), y: 0, width: layout.tabWidth, height: 1).insetBy(dx: -Self.fadeWidth, dy: 0),
    )
  }

  @objc private func scrolled() {
    updateFade()
    for tabView in tabViews.values where drag == nil {
      tabView.updateHover()
    }
  }

  private func updateFade() {
    let visible = scrollView.contentView.bounds
    let hasLeft = visible.minX > 0.5
    let hasRight = visible.maxX < contentView.frame.width - 0.5
    guard hasLeft || hasRight, visible.width > 0 else {
      maskedView.layer!.mask = nil
      return
    }
    let fade = min(Self.fadeWidth / visible.width, 0.5)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = maskedView.bounds
    fadeMask.locations = [0, fade as NSNumber, (1 - fade) as NSNumber, 1]
    let clear = CGColor(gray: 0, alpha: 0)
    let opaque = CGColor(gray: 0, alpha: 1)
    fadeMask.colors = [hasLeft ? clear : opaque, opaque, opaque, hasRight ? clear : opaque]
    maskedView.layer!.mask = fadeMask
    CATransaction.commit()
  }
}

private final class TabTrackView: NSView {
  override var wantsUpdateLayer: Bool {
    true
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer!.cornerRadius = 14
    layer!.masksToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func updateLayer() {
    layer!.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
  }
}

private final class TabSeparatorView: NSView {
  override var wantsUpdateLayer: Bool {
    true
  }

  override func updateLayer() {
    layer!.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
  }
}

private final class TabScrollView: NSScrollView {
  /// A mouse wheel only turns up and down.
  override func scrollWheel(with event: NSEvent) {
    guard !event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
      super.scrollWheel(with: event)
      return
    }
    var bounds = contentView.bounds
    bounds.origin.x -= event.scrollingDeltaY * 20
    contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
    reflectScrolledClipView(contentView)
  }
}
