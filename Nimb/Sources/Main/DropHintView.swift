// SPDX-License-Identifier: MIT

import AppKit

/// Says what dropping the files being dragged will do, and what Option changes.
final class DropHintView: FloatingWindowView {
  private let label = NSTextField(labelWithString: "")

  override init(frame: CGRect) {
    super.init(frame: frame)
    // The blur is drawn in a sublayer, which the corner radius alone leaves square.
    layer!.masksToBounds = true
    label.font = .systemFont(ofSize: NSFont.systemFontSize)
    addSubview(label)
    label.edgesToSuperview(insets: .init(top: 8, left: 14, bottom: 8, right: 14))
    toggle(on: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func show(filesCount: Int, isOpening: Bool) {
    label.stringValue =
      if isOpening {
        "Drop to open"
      } else {
        "Drop to insert \(filesCount == 1 ? "path" : "paths"), hold ⌥ to open"
      }
    toggle(on: true)
  }

  func hide() {
    toggle(on: false)
  }
}
