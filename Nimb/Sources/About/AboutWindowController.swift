// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

final class AboutWindowController: NSWindowController {
  private var neovimVersion: String? = nil

  init() {
    let panel = NSPanel(
      contentRect: .init(x: 0, y: 0, width: 360, height: 300),
      styleMask: [.closable, .titled, .fullSizeContentView],
      backing: .buffered,
      defer: true,
    )
    panel.title = "About Nimb"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    super.init(window: panel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func show() async {
    if neovimVersion == nil {
      neovimVersion = await BundledNeovim.version()
    }
    if let window, !window.isVisible {
      // A new view each time, so the logo is drawn again.
      let hostingController = NSHostingController(rootView: AboutView(neovimVersion: neovimVersion))
      hostingController.sizingOptions = [.preferredContentSize]
      hostingController.safeAreaRegions = []
      window.contentViewController = hostingController
      window.setContentSize(hostingController.view.fittingSize)
      window.center()
    }
    showWindow(nil)
    // With keyboard navigation on, the first link would open with a focus ring.
    window?.makeFirstResponder(nil)
  }
}
