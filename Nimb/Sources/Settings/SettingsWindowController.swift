// SPDX-License-Identifier: MIT

import AppKit
import NimbState

public class SettingsWindowController: NSWindowController, Rendering {
  private class CustomWindow: NSPanel { }

  public var renderContext: RenderContext! = nil

  private let customWindow = CustomWindow(
    contentRect: .init(x: 0, y: 0, width: 500, height: 400),
    styleMask: [.closable, .titled],
    backing: .buffered,
    defer: true,
  )
  private let viewController: SettingsViewController

  init(
    store: Store,
    setLigaturesEnabled: @escaping (Bool) -> Void,
    setThinStrokes: @escaping (ThinStrokes) -> Void,
    applyCommandLineSetting: @escaping () -> Void,
    setMessagesCorner: @escaping (MessagesCorner) -> Void,
  ) {
    viewController = .init(
      store: store,
      setLigaturesEnabled: setLigaturesEnabled,
      setThinStrokes: setThinStrokes,
      applyCommandLineSetting: applyCommandLineSetting,
      setMessagesCorner: setMessagesCorner,
    )
    customWindow.contentViewController = viewController
    customWindow.title = "Settings"
    customWindow.toolbarStyle = .preference
    customWindow.isReleasedWhenClosed = false
    customWindow.center()
    super.init(window: customWindow)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func render() {
    renderChildren(viewController)
  }

  func selectTab(named name: String) {
    viewController.selectTab(named: name)
  }
}
