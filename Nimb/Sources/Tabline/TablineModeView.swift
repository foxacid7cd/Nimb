// SPDX-License-Identifier: MIT

import AppKit
import NimbCore

/// The current mode as a tinted capsule beside the window buttons.
final class TablineModeView: NSView {
  private static let labels = [
    "NORMAL", "INSERT", "VISUAL", "SELECT", "REPLACE", "COMMAND", "TERMINAL", "PENDING",
  ]

  private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
  private static let kern: CGFloat = 0.6

  private static let width: CGFloat = labels
    .map { attributedLabel($0, color: .labelColor).size().width.rounded(.up) }
    .max()! + 18

  private static let paragraphStyle: NSParagraphStyle = {
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.alignment = .center
    return paragraphStyle
  }()

  override var wantsUpdateLayer: Bool {
    true
  }

  override var intrinsicContentSize: NSSize {
    .init(width: Self.width, height: 18)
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
    let color = isActive ? mode.map(Self.color(forMode:)) ?? .systemBlue : .secondaryLabelColor
    layer!.backgroundColor = color.withAlphaComponent(isActive ? 0.2 : 0.12).cgColor
  }

  private static func attributedLabel(_ label: String, color: NSColor) -> NSAttributedString {
    .init(string: label, attributes: [
      .font: font,
      .kern: kern,
      .foregroundColor: color,
      .paragraphStyle: paragraphStyle,
    ])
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
      "NORMAL"
    }
  }

  /// Neovim names the mode and nothing about its colour, so these are chosen here.
  private static func color(forMode mode: String) -> NSColor {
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
      .systemBlue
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
      color: isActive ? Self.color(forMode: mode) : .secondaryLabelColor,
    )
    needsDisplay = true
  }
}
