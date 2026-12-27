// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// Shows a float that reaches past the edge of its external window, such as a
/// popup menu. The window keeps the keyboard.
final class DetachedFloatPanel: NSPanel {
  override var canBecomeKey: Bool {
    false
  }

  override var canBecomeMain: Bool {
    false
  }

  let gridsView: GridsView

  init(store: Store, gridID: Grid.ID) {
    gridsView = .init(store: store, rootGridID: gridID)
    super.init(
      contentRect: .init(),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: true,
    )
    let view = NSView()
    view.wantsLayer = true
    view.clipsToBounds = true
    view.addSubview(gridsView)
    gridsView.leading(to: view)
    gridsView.topToSuperview()
    contentView = view
    hasShadow = true
    hidesOnDeactivate = false
    animationBehavior = .none
    allowsConcurrentViewDrawing = true
    isReleasedWhenClosed = false
  }

  func render(_ renderContext: RenderContext, frame: NSRect) {
    if renderContext.updates.isAppearanceUpdated {
      follow(renderContext.state.appearance)
    }
    if self.frame != frame {
      setFrame(frame, display: false)
    }
    gridsView.update(renderContext: renderContext)
    gridsView.render()
  }
}
