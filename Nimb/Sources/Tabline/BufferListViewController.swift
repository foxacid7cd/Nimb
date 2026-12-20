// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// The buffers as a list to filter by typing. Return or a click switches to
/// one; its close button, or ⌘⌫ on the selected one, closes it.
final class BufferListViewController: NSViewController {
  private static let rowHeight: CGFloat = 32
  private static let maximumVisibleRows = 12
  private static let width: CGFloat = 400

  var selected: ((Buffer) -> Void)? = nil
  var closed: ((Buffer) -> Void)? = nil
  var dismissed: (() -> Void)? = nil

  private var buffers = [Buffer]()
  private var currentBufferID: Buffer.ID? = nil
  private var shownBuffers = [Buffer]()
  private let searchField = NSSearchField()
  private let scrollView = NSScrollView()
  private let tableView = NSTableView()
  private let emptyLabel = NSTextField(labelWithString: "No Matching Buffers")

  private var selectedBuffer: Buffer? {
    shownBuffers.indices.contains(tableView.selectedRow) ? shownBuffers[tableView.selectedRow] : nil
  }

  override func loadView() {
    let view = NSView()

    searchField.placeholderString = "Filter Buffers"
    searchField.delegate = self
    searchField.focusRingType = .none
    view.addSubview(searchField)
    searchField.top(to: view, offset: 10)
    searchField.leading(to: view, offset: 10)
    searchField.trailing(to: view, offset: -10)

    let column = NSTableColumn(identifier: .init("buffer"))
    column.resizingMask = .autoresizingMask
    tableView.addTableColumn(column)
    tableView.headerView = nil
    tableView.style = .inset
    tableView.rowHeight = Self.rowHeight
    tableView.intercellSpacing = .zero
    tableView.backgroundColor = .clear
    tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    tableView.refusesFirstResponder = true
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.action = #selector(rowClicked)

    scrollView.documentView = tableView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = .init(top: 0, left: 0, bottom: 6, right: 0)
    view.addSubview(scrollView)
    scrollView.topToBottom(of: searchField, offset: 6)
    scrollView.leading(to: view)
    scrollView.trailing(to: view)
    scrollView.bottom(to: view)

    emptyLabel.textColor = .tertiaryLabelColor
    emptyLabel.font = .systemFont(ofSize: 12)
    emptyLabel.isHidden = true
    view.addSubview(emptyLabel)
    emptyLabel.centerX(to: scrollView)
    emptyLabel.centerY(to: scrollView, offset: -3)

    self.view = view
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(searchField)
  }

  func update(buffers: [Buffer], currentBufferID: Buffer.ID) {
    let selectedID = tableView.selectedRow >= 0 && tableView.selectedRow < shownBuffers.count
      ? shownBuffers[tableView.selectedRow].id
      : nil
    self.buffers = buffers
    self.currentBufferID = currentBufferID
    loadViewIfNeeded()
    reload(selecting: selectedID ?? currentBufferID)
  }

  private func reload(selecting bufferID: Buffer.ID?) {
    let previousRow = tableView.selectedRow
    shownBuffers = buffers.filtered(by: searchField.stringValue)
    tableView.reloadData()
    emptyLabel.isHidden = !shownBuffers.isEmpty

    let row = shownBuffers.firstIndex { $0.id == bufferID }
      ?? (shownBuffers.isEmpty ? nil : min(max(previousRow, 0), shownBuffers.count - 1))
    if let row {
      tableView.selectRowIndexes([row], byExtendingSelection: false)
      tableView.scrollRowToVisible(row)
    }

    let rows = CGFloat(min(max(shownBuffers.count, 1), Self.maximumVisibleRows))
    preferredContentSize = .init(width: Self.width, height: 10 + 22 + 6 + rows * Self.rowHeight + 10 + 6)
  }

  private func moveSelection(by offset: Int) {
    guard !shownBuffers.isEmpty else {
      return
    }
    let row = min(max(tableView.selectedRow + offset, 0), shownBuffers.count - 1)
    tableView.selectRowIndexes([row], byExtendingSelection: false)
    tableView.scrollRowToVisible(row)
  }

  @objc private func rowClicked() {
    guard shownBuffers.indices.contains(tableView.clickedRow) else {
      return
    }
    selected?(shownBuffers[tableView.clickedRow])
  }
}

extension BufferListViewController: NSTableViewDataSource, NSTableViewDelegate {
  func numberOfRows(in _: NSTableView) -> Int {
    shownBuffers.count
  }

  func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("buffer")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? BufferListCellView
      ?? BufferListCellView()
    cell.identifier = identifier
    let buffer = shownBuffers[row]
    cell.configure(buffer: buffer, isCurrent: buffer.id == currentBufferID)
    cell.closed = { [weak self] in self?.closed?(buffer) }
    return cell
  }

  func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
    BufferListRowView()
  }
}

extension BufferListViewController: NSSearchFieldDelegate {
  func controlTextDidChange(_: Notification) {
    reload(selecting: nil)
    if !shownBuffers.isEmpty {
      tableView.selectRowIndexes([0], byExtendingSelection: false)
      tableView.scrollRowToVisible(0)
    }
  }

  func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveUp(_:)):
      moveSelection(by: -1)

    case #selector(NSResponder.moveDown(_:)):
      moveSelection(by: 1)

    case #selector(NSResponder.insertNewline(_:)):
      if let selectedBuffer {
        selected?(selectedBuffer)
      }

    case #selector(NSResponder.cancelOperation(_:)):
      guard searchField.stringValue.isEmpty else {
        return false
      }
      dismissed?()

    case #selector(NSResponder.deleteToBeginningOfLine(_:)):
      guard searchField.stringValue.isEmpty, let selectedBuffer else {
        return false
      }
      closed?(selectedBuffer)

    default:
      return false
    }
    return true
  }
}

/// Shows its cell's close button while hovered or selected.
private final class BufferListRowView: NSTableRowView {
  override var isSelected: Bool {
    didSet {
      renderCloseButton()
    }
  }

  private var trackingArea: NSTrackingArea? = nil
  private var isHovered = false {
    didSet {
      renderCloseButton()
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    trackingArea = .init(
      rect: bounds,
      options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
      owner: self,
      userInfo: nil,
    )
    addTrackingArea(trackingArea!)
  }

  override func mouseEntered(with _: NSEvent) {
    isHovered = true
  }

  override func mouseExited(with _: NSEvent) {
    isHovered = false
  }

  override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    renderCloseButton()
  }

  private func renderCloseButton() {
    for case let cell as BufferListCellView in subviews {
      cell.showsCloseButton = isHovered || isSelected
    }
  }
}

private final class BufferListCellView: NSTableCellView {
  var closed: (() -> Void)? = nil

  var showsCloseButton = false {
    didSet {
      closeButton.isHidden = !showsCloseButton
    }
  }

  private let iconView = NSImageView()
  private let nameField = NSTextField(labelWithString: "")
  private let directoryField = NSTextField(labelWithString: "")
  private let closeButton = NSButton()

  init() {
    super.init(frame: .zero)

    iconView.imageScaling = .scaleProportionallyUpOrDown
    addSubview(iconView)
    iconView.leading(to: self, offset: 4)
    iconView.centerY(to: self)
    iconView.size(.init(width: 18, height: 18))

    nameField.lineBreakMode = .byTruncatingMiddle
    nameField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    nameField.setContentCompressionResistancePriority(.init(rawValue: 600), for: .horizontal)
    addSubview(nameField)
    nameField.leadingToTrailing(of: iconView, offset: 8)
    nameField.centerY(to: self)

    directoryField.font = .systemFont(ofSize: 11)
    directoryField.textColor = .secondaryLabelColor
    directoryField.lineBreakMode = .byTruncatingHead
    directoryField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    directoryField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addSubview(directoryField)
    directoryField.leadingToTrailing(of: nameField, offset: 8)
    directoryField.firstBaselineAnchor.constraint(equalTo: nameField.firstBaselineAnchor).isActive = true

    closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close Buffer")?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    closeButton.isBordered = false
    closeButton.contentTintColor = .tertiaryLabelColor
    closeButton.toolTip = "Close Buffer"
    closeButton.target = self
    closeButton.action = #selector(closeClicked)
    closeButton.isHidden = true
    closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    addSubview(closeButton)
    closeButton.leadingToTrailing(of: directoryField, offset: 6, relation: .equalOrGreater)
    closeButton.trailing(to: self, offset: -6)
    closeButton.centerY(to: self)
    closeButton.size(.init(width: 18, height: 18))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func configure(buffer: Buffer, isCurrent: Bool) {
    iconView.image = TablineItemView.icon(forBufferName: buffer.name)
    nameField.stringValue = buffer.displayName
    nameField.font = .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
    directoryField.stringValue = buffer.directory ?? ""
    toolTip = buffer.name.isEmpty ? nil : buffer.name
  }

  @objc private func closeClicked() {
    closed?()
  }
}
