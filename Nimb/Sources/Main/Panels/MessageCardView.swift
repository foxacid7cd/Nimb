// SPDX-License-Identifier: MIT

import AppKit
import NimbState

final class MessageCardView: PanelMaterialView {
  var onDismiss: (() -> Void)? = nil
  var onShowAll: (() -> Void)? = nil

  private let iconView = NSImageView()
  private let textView = PanelTextView()
  private let repeatsLabel = NSTextField.panelLabel(size: 11, weight: .semibold)
  private let moreLabel = NSTextField.panelLabel(size: 12)
  private let showAllButton = PanelButton(label: "Show all", key: "g<", isProminent: false)
  private let separatorView = NSBox()

  override init() {
    super.init()
    separatorView.boxType = .separator
    showAllButton.onClick = { [weak self] in
      self?.onShowAll?()
    }
    for view in [iconView, textView, repeatsLabel, moreLabel, showAllButton, separatorView] {
      contentView.addSubview(view)
    }
  }

  override func mouseDown(with _: NSEvent) {
    onDismiss?()
  }

  /// Returns the size the card takes.
  func show(_ card: MessageCard, metrics: PanelMetrics, state: State) -> CGSize {
    follow(state.appearance)
    let symbol: (name: String, color: NSColor, label: String)? =
      switch card.kind {
      case .info:
        ("info.circle.fill", .secondaryLabelColor, "Message")
      case .warning:
        ("exclamationmark.triangle.fill", .systemYellow, "Warning")
      case .error:
        ("xmark.octagon.fill", .systemRed, "Error")
      case .output:
        nil
      }
    iconView.isHidden = symbol == nil
    if let symbol {
      iconView.image = NSImage(systemSymbolName: symbol.name, accessibilityDescription: symbol.label)
      iconView.contentTintColor = symbol.color
    }
    borderColor = [.warning, .error].contains(card.kind) ? symbol?.color.withAlphaComponent(0.5) : nil

    textView.show(card.rows, state: state)
    let textSize = textView.fittingTextSize
    let textX = symbol == nil ? PanelMetrics.padding : PanelMetrics.cardIconWidth
    let hasRepeats = card.repeatsCount > 1
    let trailing = hasRepeats ? PanelMetrics.cardRepeatsWidth : PanelMetrics.padding
    let width = min(
      max(PanelMetrics.minimumCardWidth, textX + textSize.width + trailing),
      metrics.width - 2 * PanelMetrics.padding,
    )

    let hasHeader = card.hiddenLinesCount > 0
    for view in [moreLabel, showAllButton, separatorView] {
      view.isHidden = !hasHeader
    }
    let top = hasHeader ? PanelMetrics.cardHeaderHeight : 0
    if hasHeader {
      let lines = card.hiddenLinesCount == 1 ? "line" : "lines"
      moreLabel.stringValue = "\(card.hiddenLinesCount) more \(lines) \(card.showsEnd ? "above" : "below")"
      let buttonWidth = showAllButton.fittingWidth
      let labelHeight = moreLabel.fittingSize.height
      showAllButton.frame = .init(x: width - 7 - buttonWidth, y: 6, width: buttonWidth, height: top - 12)
      moreLabel.frame = .init(
        x: PanelMetrics.padding,
        y: (top - labelHeight) / 2,
        width: max(0, showAllButton.frame.minX - 2 * PanelMetrics.padding),
        height: labelHeight,
      )
      separatorView.frame = .init(x: 0, y: top, width: width, height: 1)
    }

    let rowHeight = metrics.cellSize.height
    iconView.frame = .init(x: 13, y: top + 11.5 + (rowHeight - 16) / 2, width: 16, height: 16)
    textView.frame = .init(
      x: textX,
      y: top + 11.5,
      width: max(0, width - textX - (hasRepeats ? trailing : 0)),
      height: textSize.height,
    )
    repeatsLabel.isHidden = !hasRepeats
    if hasRepeats {
      repeatsLabel.stringValue = "×\(card.repeatsCount)"
      let size = repeatsLabel.fittingSize
      repeatsLabel.frame = .init(
        x: width - PanelMetrics.padding - size.width,
        y: top + 11.5 + (rowHeight - size.height) / 2,
        width: size.width,
        height: size.height,
      )
    }
    return .init(width: width, height: metrics.height(of: card))
  }
}
