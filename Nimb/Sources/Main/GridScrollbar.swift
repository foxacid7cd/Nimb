// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import NimbRendering

/// The system's overlay scroller, from a scroll view over an empty document as
/// tall as the buffer: AppKit shows, widens and fades it as anywhere else.
final class GridScrollbar: NSScrollView {
  private final class DocumentView: NSView {
    override var isFlipped: Bool {
      true
    }
  }

  private final class Scroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool {
      true
    }

    private(set) var isTracking = false

    override func mouseDown(with event: NSEvent) {
      isTracking = true
      super.mouseDown(with: event)
      isTracking = false
    }
  }

  /// Pages scroll on for a while after the click, and Neovim answers late.
  private static let settlingTime: TimeInterval = 0.5
  private static let width: CGFloat = 24

  /// AppKit sets the system's preference, but a legacy scroller would cover text.
  override var scrollerStyle: NSScroller.Style {
    get {
      .overlay
    }
    set {
      super.scrollerStyle = .overlay
    }
  }

  private let scroll: (References.Window, Int) -> Void
  private let scroller = Scroller()
  private let document = DocumentView()
  private var geometry: GridScrollbarGeometry? = nil
  private var windowID: References.Window? = nil
  private var isSynchronizing = false
  /// What the user scrolled to, so Neovim's answers do not pull the knob back.
  private var requestedTopLines = [Int]()
  private var requestedAt: TimeInterval = 0

  init(scroll: @escaping (References.Window, Int) -> Void) {
    self.scroll = scroll
    super.init(frame: .zero)
    drawsBackground = false
    automaticallyAdjustsContentInsets = false
    verticalScrollElasticity = .none
    verticalScroller = scroller
    hasVerticalScroller = true
    super.scrollerStyle = .overlay
    documentView = document
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Only the scroller, and only while it shows: the rest is the text's.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let view = super.hitTest(point)
    return view?.isDescendant(of: scroller) == true ? view : nil
  }

  override func scrollWheel(with event: NSEvent) {
    superview?.scrollWheel(with: event)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateKnobStyle()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateKnobStyle()
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    guard !isSynchronizing, let geometry, let windowID else {
      return
    }
    let topLine = geometry.topLine(atOffset: clipView.bounds.minY)
    guard topLine != requestedTopLines.last ?? geometry.topLine else {
      return
    }
    requestedTopLines.append(topLine)
    requestedAt = ProcessInfo.processInfo.systemUptime
    scroll(windowID, topLine)
  }

  func render(geometry: GridScrollbarGeometry?, windowID: References.Window?) {
    isHidden = geometry == nil
    guard let geometry, !scroller.isTracking else {
      return
    }
    self.geometry = geometry
    self.windowID = windowID

    isSynchronizing = true
    defer { isSynchronizing = false }
    let track = geometry.track
    let newFrame = CGRect(x: track.maxX - Self.width, y: track.minY, width: Self.width, height: track.height)
    if frame != newFrame {
      frame = newFrame
    }
    let documentSize = CGSize(width: Self.width, height: geometry.documentHeight)
    if document.frame.size != documentSize {
      document.setFrameSize(documentSize)
    }
    guard !isAnswer(geometry.topLine) else {
      return
    }
    requestedTopLines = []
    if contentView.bounds.minY != geometry.offset {
      asScrollGesture {
        contentView.scroll(to: .init(x: 0, y: geometry.offset))
        reflectScrolledClipView(contentView)
        flashScrollers()
      }
    }
  }

  /// AppKit widens and keeps the scroller under the pointer only after a scroll
  /// gesture, which never reaches this view, and has no public call for one.
  private func asScrollGesture(_ scroll: () -> Void) {
    let pairSelector = NSSelectorFromString("scrollerImpPair")
    let beginSelector = NSSelectorFromString("beginScrollGesture")
    let endSelector = NSSelectorFromString("endScrollGesture")
    guard
      responds(to: pairSelector),
      let pair = perform(pairSelector)?.takeUnretainedValue() as? NSObject,
      pair.responds(to: beginSelector),
      pair.responds(to: endSelector)
    else {
      scroll()
      return
    }
    pair.perform(beginSelector)
    scroll()
    pair.perform(endSelector)
  }

  private func isAnswer(_ topLine: Int) -> Bool {
    topLine == requestedTopLines.last
      || (ProcessInfo.processInfo.systemUptime - requestedAt < Self.settlingTime && requestedTopLines.contains(topLine))
  }

  private func updateKnobStyle() {
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    scrollerKnobStyle = isDark ? .light : .dark
  }
}
