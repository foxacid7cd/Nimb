// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

public class MainViewController: NSViewController, Rendering {
  /// Kept free around the grid, besides what a whole number of cells leaves.
  static let gridInsets = NSEdgeInsets(top: 4, left: 8, bottom: 0, right: 8)

  public var renderContext: RenderContext! = nil

  let gridsView: GridsView
  let panelsView: PanelsView

  private let store: Store
  private let minOuterGridSize: IntegerSize
  private lazy var tablineView = TablineView(store: store)
  private lazy var tabBarView = TabBarView(store: store)
  private var tabBarHeightConstraint: NSLayoutConstraint! = nil
  private lazy var gridsContainerView = NSView()
  private lazy var gridMarginsView = OuterGridMarginsView()
  private lazy var loadingIndicator = NSProgressIndicator()
  private var isWaitingForFirstGridFrame = true
  private var preMaximizeWindowFrame: CGRect? = nil
  private lazy var visualBellView = NSView()
  private lazy var progressBarView = ProgressBarView()
  private let reportOuterGridSizeChangedContinuation: AsyncStream<IntegerSize>.Continuation
  private var reportOuterGridSizeChangedTask: Task<Void, Never>? = nil

  init(store: Store, minOuterGridSize: IntegerSize) {
    self.store = store
    self.minOuterGridSize = minOuterGridSize
    gridsView = .init(store: store)
    panelsView = .init(store: store)
    gridsView.commandLineGridsView = panelsView.commandLineView.gridsView
    let reportOuterGridSizeChanged: AsyncStream<IntegerSize>
    (
      reportOuterGridSizeChanged,
      reportOuterGridSizeChangedContinuation,
    ) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    super.init(nibName: nil, bundle: nil)

    panelsView.onDismissMessages = { [weak self] in
      self?.gridsView.dismissMessages()
    }
    gridsView.onOuterGridFirstFramePresented = { [weak self] in
      self?.isWaitingForFirstGridFrame = false
      self?.renderLoadingIndicator()
    }

    // One resize in flight at a time, the newest size waiting behind it, so a
    // live resize follows Neovim's pace. The timeout keeps a stuck reply from blocking later sizes.
    reportOuterGridSizeChangedTask = Task {
      for await outerGridSize in reportOuterGridSizeChanged {
        await withTaskGroup { group in
          group.addTask {
            _ = try? await store.api.call(
              APIFunctions.NvimUITryResizeGrid(
                grid: Grid.OuterID,
                width: outerGridSize.columnsCount,
                height: outerGridSize.rowsCount,
              ),
            )
          }
          group.addTask {
            try? await Task.sleep(for: .milliseconds(500))
          }
          await group.next()
          group.cancelAll()
        }
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    reportOuterGridSizeChangedTask?.cancel()
  }

  override public func loadView() {
    let view = NSView()
    view.wantsLayer = true

    tablineView.setContentCompressionResistancePriority(
      .init(rawValue: 900),
      for: .vertical,
    )
    view.addSubview(tablineView)
    tablineView.topToSuperview()
    tablineView.leading(to: view)
    tablineView.trailing(to: view)

    let tablineDoubleClickGestureRecognizer = NSClickGestureRecognizer(
      target: self,
      action: #selector(handleTablineDoubleClick),
    )
    tablineDoubleClickGestureRecognizer.delaysPrimaryMouseButtonEvents = false
    tablineDoubleClickGestureRecognizer.numberOfClicksRequired = 2
    tablineView.addGestureRecognizer(tablineDoubleClickGestureRecognizer)

    view.addSubview(tabBarView)
    tabBarView.topToBottom(of: tablineView)
    tabBarView.leading(to: view)
    tabBarView.trailing(to: view)
    tabBarHeightConstraint = tabBarView.height(0)

    view.addSubview(
      gridsContainerView,
      positioned: .below,
      relativeTo: tablineView,
    )
    gridsContainerView.translatesAutoresizingMaskIntoConstraints = false
    gridsContainerView.clipsToBounds = true
    gridsContainerView.topToBottom(of: tabBarView)
    gridsContainerView.setContentHuggingPriority(.defaultLow, for: .horizontal)
    gridsContainerView.setContentHuggingPriority(.defaultLow, for: .vertical)
    gridsContainerView.leading(to: view)
    gridsContainerView.trailing(to: view)
    gridsContainerView.bottomToSuperview()

    gridsContainerView.addSubview(gridsView)
    gridsView.centerXToSuperview()
    gridsView.topToSuperview(offset: Self.gridInsets.top)

    gridsContainerView.addSubview(gridMarginsView)
    gridMarginsView.edgesToSuperview()

    gridsContainerView.addSubview(panelsView)
    panelsView.leading(to: gridsView)
    panelsView.trailing(to: gridsView)
    panelsView.top(to: gridsView)
    panelsView.bottom(to: gridsView)

    loadingIndicator.style = .spinning
    loadingIndicator.controlSize = .regular
    loadingIndicator.setAccessibilityLabel("Loading Neovim")
    gridsContainerView.addSubview(loadingIndicator)
    loadingIndicator.centerInSuperview()
    loadingIndicator.startAnimation(nil)

    view.addSubview(progressBarView)
    progressBarView.bottom(to: tabBarView)
    progressBarView.leading(to: view)
    progressBarView.trailing(to: view)
    progressBarView.height(2)

    visualBellView.wantsLayer = true
    visualBellView.layer!.backgroundColor = NSColor.white.cgColor
    visualBellView.layer!.opacity = 0
    view.addSubview(visualBellView)
    visualBellView.edgesToSuperview()

    self.view = view
  }

  override public func viewDidLayout() {
    super.viewDidLayout()

    if let window = view.window {
      let titleBarHeight = window.contentView!.frame.height - window
        .contentLayoutRect.height
      // Zero in full screen, where the system's title bar is in a window of its own.
      if titleBarHeight > 0 {
        tablineView.preferredViewHeight = titleBarHeight
      }
    }
    updateGridMargins()
  }

  public func render() {
    renderLoadingIndicator()

    if
      updates.isFontUpdated,
      state.pendingFonts.isEmpty,
      state.outerGrid?.size != fittingOuterGridSize(font: state.font)
    {
      reportOuterGridSizeChanged()
    }

    if updates.isAppearanceUpdated {
      showBackground(of: state.appearance)
    }

    renderChildren(tablineView, tabBarView)
    renderTabBarHeight()

    if updates.isProgressUpdated {
      progressBarView.progress = state.progress
    }

    if updates.isBellRung {
      NSSound.beep()
    }

    if updates.isVisualBellRung {
      flashVisualBell()
    }

    // First, so that marked text finds the command line in place.
    renderChildren(panelsView, gridsView)

    if updates.gridUpdates[Grid.OuterID] != nil || !updates.updatedLayoutGridIDs.isEmpty || updates.isAppearanceUpdated || updates.isHighlightsUpdated || updates.isFontUpdated {
      gridMarginsView.margins = .init(state: state)
      updateGridMargins()
    }
  }

  public func windowFrame(
    forGridID gridID: Grid.ID,
    gridFrame: IntegerRectangle,
  )
    -> CGRect?
  {
    gridsView.windowFrame(forGridID: gridID, gridFrame: gridFrame)
  }

  @discardableResult
  public func reportOuterGridSizeChanged() -> IntegerSize {
    let outerGridSize = outerGridSize(font: state.latestFont)
    requestOuterGridSize(outerGridSize)
    return outerGridSize
  }

  func showBackground(of appearance: Appearance) {
    let color = appearance.defaultBackgroundColor.cg
    view.layer!.backgroundColor = color
    gridsView.layer?.backgroundColor = color
  }

  func setTrafficLightsShown(_ areShown: Bool) {
    tablineView.areTrafficLightsShown = areShown
  }

  func requestOuterGridSize(_ size: IntegerSize) {
    reportOuterGridSizeChangedContinuation.yield(size)
  }

  func fittingOuterGridSize(font: Font) -> IntegerSize? {
    view.layoutSubtreeIfNeeded()
    let size = outerGridSize(font: font)
    return size.columnsCount > 0 && size.rowsCount > 0 ? size : nil
  }

  private func outerGridSize(font: Font) -> IntegerSize {
    let size = gridsContainerView.frame.size
    let insets = Self.gridInsets
    // The addition absorbs what dividing a multiple of the cell size can lose.
    return .init(
      columnsCount: max(0, Int((size.width - insets.left - insets.right) / font.cellWidth + 0.01)),
      rowsCount: max(0, Int((size.height - insets.top - insets.bottom) / font.cellHeight + 0.01)),
    )
  }

  private func updateGridMargins() {
    guard isRendered, let outerGrid = state.outerGrid else {
      return
    }
    gridMarginsView.update(gridFrame: gridsView.frame, gridSize: outerGrid.size, cellSize: state.font.cellSize)
  }

  private func renderTabBarHeight() {
    let height = tabBarView.isShown ? TabBarView.height : 0
    guard tabBarHeightConstraint.constant != height else {
      return
    }
    tabBarHeightConstraint.constant = height
    view.layoutSubtreeIfNeeded()
    if state.outerGrid != nil {
      reportOuterGridSizeChanged()
    }
  }

  private func renderLoadingIndicator() {
    if isRendered, state.outerGrid == nil {
      isWaitingForFirstGridFrame = true
    }
    let isLoading = isWaitingForFirstGridFrame
    loadingIndicator.isHidden = !isLoading
    if isLoading {
      loadingIndicator.startAnimation(nil)
    } else {
      loadingIndicator.stopAnimation(nil)
    }
  }

  private func flashVisualBell() {
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0.25
    animation.toValue = 0
    animation.duration = 0.12
    visualBellView.layer!.add(animation, forKey: "visualBell")
  }

  @objc private func handleTablineDoubleClick(_ recognizer: NSClickGestureRecognizer) {
    guard
      !tablineView.isOverBufferButton(recognizer.location(in: tablineView)),
      let window = view.window,
      !window.styleMask.contains(.fullScreen),
      let screen = window.screen ?? .main
    else {
      return
    }

    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "Minimize":
      window.miniaturize(nil)
      return

    case "None":
      return

    default:
      break
    }

    let isMaximized = window.frame == screen.visibleFrame

    if !isMaximized {
      if window.frame != screen.visibleFrame {
        preMaximizeWindowFrame = window.frame
        window.setFrame(
          screen.visibleFrame,
          display: true,
          animate: true,
        )
      }

    } else if let preMaximizeWindowFrame, window.frame != preMaximizeWindowFrame {
      window.setFrame(preMaximizeWindowFrame, display: true, animate: true)
    }
  }
}
