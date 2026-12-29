// SPDX-License-Identifier: MIT

import AppKit
import NimbState
import SwiftUI

public final class SettingsViewController: NSTabViewController, Rendering {
  public var renderContext: RenderContext! = nil

  private let model: SettingsModel

  init(
    store: Store,
    setLigaturesEnabled: @escaping (Bool) -> Void,
    setThinStrokes: @escaping (ThinStrokes) -> Void,
    applyCommandLineSetting: @escaping () -> Void,
    setMessagesCorner: @escaping (MessagesCorner) -> Void,
  ) {
    model = .init(
      store: store,
      setLigaturesEnabled: setLigaturesEnabled,
      setThinStrokes: setThinStrokes,
      applyCommandLineSetting: applyCommandLineSetting,
      setMessagesCorner: setMessagesCorner,
    )
    super.init(nibName: nil, bundle: nil)

    tabStyle = .toolbar
    addTab(title: "General", symbol: "gearshape", view: SettingsGeneralView(model: model))
    addTab(title: "Appearance", symbol: "paintbrush", view: SettingsAppearanceView(model: model))
    addTab(title: "Startup", symbol: "power", view: SettingsStartupView(model: model))
    addTab(title: "Advanced", symbol: "wrench.and.screwdriver", view: SettingsAdvancedView(model: model))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func render() {
    model.update(state: state)
  }

  func selectTab(named name: String) {
    if let index = tabViewItems.firstIndex(where: { $0.label.lowercased() == name.lowercased() }) {
      selectedTabViewItemIndex = index
    }
  }

  private func addTab(title: String, symbol: String, view: some View) {
    let hostingController = NSHostingController(rootView: view)
    hostingController.sizingOptions = [.preferredContentSize]
    let item = NSTabViewItem(viewController: hostingController)
    item.label = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    addTabViewItem(item)
  }
}
