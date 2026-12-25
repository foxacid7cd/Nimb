// SPDX-License-Identifier: MIT

import NimbCore
import Synchronization

/// Plain data, so copying and comparing cells takes no reference counting. A
/// character of one scalar is stored inline, a longer grapheme as an index into
/// a shared table.
public struct Cell: Sendable, Hashable, BitwiseCopyable {
  public static let whitespace = Self(content: 0x20, isDoubleWidth: false, highlightID: 0)

  private static let graphemeFlag: UInt32 = 1 << 31

  public var isDoubleWidth: Bool

  /// 0 for no character, as in the right half of a double-width one.
  private var content: UInt32
  private var storedHighlightID: Int32

  public var highlightID: Highlight.ID {
    get { Highlight.ID(storedHighlightID) }
    set { storedHighlightID = Int32(truncatingIfNeeded: newValue) }
  }

  public var hasCharacter: Bool {
    content != 0
  }

  /// Whether the text holds more than one Unicode scalar.
  public var isGraphemeCluster: Bool {
    content & Self.graphemeFlag != 0
  }

  public var character: Character? {
    if isGraphemeCluster {
      return Character(GraphemeTable.string(at: content & ~Self.graphemeFlag))
    }
    return hasCharacter ? Unicode.Scalar(content).map(Character.init) : nil
  }

  /// Character.isWhitespace without building a Character for the usual case.
  public var isWhitespace: Bool {
    if content < 0x80 {
      return content == 0x20 || (content &- 0x09) <= 0x04
    }
    if isGraphemeCluster {
      return character?.isWhitespace ?? false
    }
    return Unicode.Scalar(content)?.properties.isWhitespace ?? false
  }

  var asciiByte: UInt8? {
    content < 0x80 ? UInt8(truncatingIfNeeded: content) : nil
  }

  public init(character: Character?, isDoubleWidth: Bool, highlightID: Highlight.ID) {
    self.init(
      content: character.map { Self.content(of: String($0)) } ?? 0,
      isDoubleWidth: isDoubleWidth,
      highlightID: highlightID,
    )
  }

  /// scalarValue is a valid Unicode scalar's value, or 0 for no character.
  public init(scalarValue: UInt32, isDoubleWidth: Bool, highlightID: Highlight.ID) {
    self.init(
      content: scalarValue < Self.graphemeFlag ? scalarValue : 0xFFFD,
      isDoubleWidth: isDoubleWidth,
      highlightID: highlightID,
    )
  }

  /// text is a cell's text as grid_line sends it: one grapheme, or empty.
  public init(text: String, isDoubleWidth: Bool, highlightID: Highlight.ID) {
    self.init(content: Self.content(of: text), isDoubleWidth: isDoubleWidth, highlightID: highlightID)
  }

  private init(content: UInt32, isDoubleWidth: Bool, highlightID: Highlight.ID) {
    self.content = content
    storedHighlightID = Int32(truncatingIfNeeded: highlightID)
    self.isDoubleWidth = isDoubleWidth
  }

  private static func content(of text: String) -> UInt32 {
    var scalars = text.unicodeScalars.makeIterator()
    guard let first = scalars.next() else {
      return 0
    }
    if scalars.next() == nil {
      return first.value
    }
    // Past the table's cap a new cluster keeps only its first scalar.
    guard let index = GraphemeTable.index(of: text) else {
      return first.value
    }
    return graphemeFlag | index
  }

  public func appendUTF8(to bytes: inout [UInt8]) {
    if isGraphemeCluster {
      bytes.append(contentsOf: GraphemeTable.string(at: content & ~Self.graphemeFlag).utf8)
      return
    }
    switch content {
    case 0:
      break

    case ..<0x80:
      bytes.append(UInt8(content))

    case ..<0x800:
      bytes.append(0xC0 | UInt8(content >> 6))
      bytes.append(0x80 | UInt8(content & 0x3F))

    case ..<0x10000:
      bytes.append(0xE0 | UInt8(content >> 12))
      bytes.append(0x80 | UInt8((content >> 6) & 0x3F))
      bytes.append(0x80 | UInt8(content & 0x3F))

    default:
      bytes.append(0xF0 | UInt8(content >> 18))
      bytes.append(0x80 | UInt8((content >> 12) & 0x3F))
      bytes.append(0x80 | UInt8((content >> 6) & 0x3F))
      bytes.append(0x80 | UInt8(content & 0x3F))
    }
  }
}

extension [Cell] {
  /// The cells of one grid_line. A run without a highlight keeps the last one,
  /// and an empty cell makes the one before it double-width.
  init(_ data: RawCellRuns, handleError: (any Error) -> Void) {
    self = []
    reserveCapacity(data.runs.reduce(into: 0) { count, run in
      count += run.repeatCount ?? 1
    })
    var highlightID = 0

    for run in data.runs {
      if let runHighlightID = run.highlightID {
        highlightID = runHighlightID
      }

      var cell: Cell
      switch run.text {
      case let .scalar(value):
        cell = Cell(scalarValue: value, isDoubleWidth: false, highlightID: highlightID)

      case let .cluster(text):
        cell = Cell(text: text, isDoubleWidth: false, highlightID: highlightID)
        if text.count > 1 {
          handleError(Failure("grid line cell text has more than one character", text))
          cell = Cell(character: text.first, isDoubleWidth: false, highlightID: highlightID)
        }
      }
      if !cell.hasCharacter, !isEmpty {
        self[count - 1].isDoubleWidth = true
      }
      for _ in 0 ..< (run.repeatCount ?? 1) {
        append(cell)
      }
    }
  }
}

/// Append-only, so an index stays valid for every copy of every grid. Capped,
/// since nothing can be evicted while any snapshot might still hold an index.
private enum GraphemeTable {
  private struct Storage {
    var strings = [String]()
    var indices = [String: UInt32]()
  }

  private static let capacity = 1 << 16

  private static let storage = Mutex(Storage())

  /// nil once the table is full.
  static func index(of string: String) -> UInt32? {
    storage.withLock { storage in
      if let index = storage.indices[string] {
        return index
      }
      guard storage.strings.count < capacity else {
        return nil
      }
      let index = UInt32(storage.strings.count)
      storage.strings.append(string)
      storage.indices[string] = index
      return index
    }
  }

  static func string(at index: UInt32) -> String {
    storage.withLock { $0.strings[Int(index)] }
  }
}
