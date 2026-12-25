// SPDX-License-Identifier: MIT

import AppKit

/// Hosts the one Metal layer every grid is drawn into, behind the grid views.
final class GridsSurfaceView: NSView {
  let surfaceLayer = GridsSurfaceLayer()

  private var backingScale: CGFloat = 0
  private var screenObserver: (any NSObjectProtocol)? = nil

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func makeBackingLayer() -> CALayer {
    surfaceLayer
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    surfaceLayer.updateDrawableSize(pointSize: newSize, scale: backingScale, presenting: false)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let scale = window?.backingScaleFactor {
      apply(backingScale: scale)
    }
    surfaceLayer.setActive(window != nil)
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
    screenObserver = window.map { window in
      NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeScreenNotification,
        object: window,
        queue: .main,
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.updateRefreshPeriod()
        }
      }
    }
    updateRefreshPeriod()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    if let scale = window?.backingScaleFactor {
      apply(backingScale: scale)
    }
  }

  private func updateRefreshPeriod() {
    if let framesPerSecond = window?.screen?.maximumFramesPerSecond, framesPerSecond > 0 {
      surfaceLayer.setRefreshPeriod(1 / Double(framesPerSecond))
    }
  }

  private func apply(backingScale scale: CGFloat) {
    guard backingScale != scale else {
      return
    }
    backingScale = scale
    surfaceLayer.contentsScale = scale
    surfaceLayer.updateDrawableSize(pointSize: bounds.size, scale: scale)
  }
}
