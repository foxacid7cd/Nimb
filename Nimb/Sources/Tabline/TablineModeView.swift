// SPDX-License-Identifier: MIT

import AppKit
import NimbCore

/// The current mode as a tinted capsule beside the window buttons.
final class TablineModeView: NSView {
  private static let normalLabel = "NORMAL"
  private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
  private static let kern: CGFloat = 0.6
  private static let padding: CGFloat = 9

  private static let paragraphStyle: NSParagraphStyle = {
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.alignment = .center
    return paragraphStyle
  }()

  override var wantsUpdateLayer: Bool {
    true
  }

  override var intrinsicContentSize: NSSize {
    .init(width: textField.attributedStringValue.size().width.rounded(.up) + 2 * Self.padding, height: 18)
  }

  var mode: String? = nil {
    didSet {
      if mode != oldValue {
        renderMode()
      }
    }
  }

  var isActive = true {
    didSet {
      if isActive != oldValue {
        renderMode()
      }
    }
  }

  private let textField = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)

    wantsLayer = true
    layer!.cornerRadius = 9
    layer!.cornerCurve = .continuous

    addSubview(textField)
    textField.leading(to: self)
    textField.trailing(to: self)
    textField.centerY(to: self)

    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)

    renderMode()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func updateLayer() {
    let color = isActive ? mode.flatMap(Self.color(forMode:)) : nil
    layer!.backgroundColor = color?.withAlphaComponent(0.2).cgColor
  }

  private static func attributedLabel(_ label: String, color: NSColor) -> NSAttributedString {
    let attributedLabel = NSMutableAttributedString(string: label, attributes: [
      .font: font,
      .kern: kern,
      .foregroundColor: color,
      .paragraphStyle: paragraphStyle,
    ])
    // Spacing after the last letter would push the word off center.
    attributedLabel.removeAttribute(.kern, range: .init(location: attributedLabel.length - 1, length: 1))
    return attributedLabel
  }

  private static func label(forMode mode: String) -> String {
    switch mode {
    case let mode where mode.hasPrefix("insert") || mode.hasPrefix("showmatch"):
      "INSERT"
    case let mode where mode.hasPrefix("replace"):
      "REPLACE"
    case let mode where mode == "visual_select" || mode.hasPrefix("select"):
      "SELECT"
    case let mode where mode.hasPrefix("visual"):
      "VISUAL"
    case let mode where mode.hasPrefix("cmdline"):
      "COMMAND"
    case let mode where mode.hasPrefix("terminal"):
      "TERMINAL"
    case let mode where mode.hasPrefix("operator"):
      "PENDING"
    default:
      normalLabel
    }
  }

  /// Neovim names the mode and nothing about its colour, so these are chosen
  /// here. Normal mode has none.
  private static func color(forMode mode: String) -> NSColor? {
    switch label(forMode: mode) {
    case "INSERT":
      .systemGreen
    case "REPLACE":
      .systemRed
    case "SELECT",
         "VISUAL":
      .systemPurple
    case "COMMAND":
      .systemOrange
    case "TERMINAL":
      .systemTeal
    case "PENDING":
      .systemYellow
    default:
      nil
    }
  }

  private func renderMode() {
    guard let mode else {
      isHidden = true
      return
    }
    isHidden = false
    textField.attributedStringValue = Self.attributedLabel(
      Self.label(forMode: mode),
      color: isActive ? Self.color(forMode: mode) ?? .secondaryLabelColor : .tertiaryLabelColor,
    )
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }
}
