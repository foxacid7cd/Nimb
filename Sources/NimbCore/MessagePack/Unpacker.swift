// SPDX-License-Identifier: MIT

import Foundation

/// Splits a msgpack stream into messages and decodes each in one pass. Bytes
/// arrive in arbitrary pieces, so a message is first scanned for its end,
/// resuming where the previous piece stopped, and decoded once it is whole.
public final class Unpacker {
  private var bytes = [UInt8]()
  /// Where the next header starts, and how many items each open container
  /// still expects.
  private var scanOffset = 0
  private var remainingItems = [Int]()

  public init() { }

  public func unpack(_ data: Data) throws -> [Value] {
    bytes.append(contentsOf: data)

    var values = [Value]()
    var messageStart = 0
    while let messageEnd = try scanMessage() {
      let value = try bytes.withUnsafeBytes { buffer in
        var reader = MessagePackReader(.init(rebasing: buffer[messageStart ..< messageEnd]))
        return try reader.readMessage()
      }
      values.append(value)
      messageStart = messageEnd
    }

    if messageStart > 0 {
      bytes.removeSubrange(0 ..< messageStart)
      scanOffset -= messageStart
    }
    return values
  }

  /// The end of the message being scanned, or nil until more bytes arrive.
  /// Works on locals: the stored properties would pay an access check per item.
  private func scanMessage() throws -> Int? {
    var offset = scanOffset
    var remaining = [Int]()
    swap(&remaining, &remainingItems)
    defer {
      scanOffset = offset
      swap(&remaining, &remainingItems)
    }

    return try bytes.withUnsafeBytes { buffer in
      while let header = try MessagePackReader.header(in: buffer, at: offset) {
        offset += header.length
        if header.items > 0 {
          remaining.append(header.items)
          continue
        }
        // A finished item can finish the containers around it in turn.
        while let last = remaining.indices.last {
          remaining[last] -= 1
          guard remaining[last] == 0 else {
            break
          }
          remaining.removeLast()
        }
        if remaining.isEmpty {
          return offset
        }
      }
      return nil
    }
  }
}

/// Reads one complete message. Takes a shortcut for redraw grid_line cells,
/// the bulk of what Neovim sends, decoding them straight into RawCellRun.
struct MessagePackReader {
  private let bytes: UnsafeRawBufferPointer
  private var position = 0

  init(_ bytes: UnsafeRawBufferPointer) {
    self.bytes = bytes
  }

  /// The size of the header at offset, payload included for anything that is
  /// not a container, and how many items a container holds. nil when the
  /// bytes stop short of it.
  @inline(__always)
  static func header(in bytes: UnsafeRawBufferPointer, at offset: Int) throws -> (length: Int, items: Int)? {
    guard offset < bytes.count else {
      return nil
    }
    let available = bytes.count - offset
    let first = bytes[offset]
    if first < 0x80 {
      return (1, 0)
    }
    if first & 0xE0 == 0xA0 {
      let length = 1 + Int(first & 0x1F)
      return available >= length ? (length, 0) : nil
    }
    if first & 0xF0 == 0x90 {
      return (1, Int(first & 0x0F))
    }

    func length(_ size: Int) -> Int? {
      guard available >= 1 + size else {
        return nil
      }
      var value = 0
      for index in 0 ..< size {
        value = value << 8 | Int(bytes[offset + 1 + index])
      }
      return value
    }

    func scalar(_ length: Int) -> (Int, Int)? {
      available >= length ? (length, 0) : nil
    }

    let byte = bytes[offset]
    switch byte {
    case 0x00 ... 0x7F,
         0xC0,
         0xC2,
         0xC3,
         0xE0 ... 0xFF:
      return (1, 0)
    case 0x80 ... 0x8F:
      return (1, Int(byte & 0x0F) * 2)
    case 0x90 ... 0x9F:
      return (1, Int(byte & 0x0F))
    case 0xA0 ... 0xBF:
      return scalar(1 + Int(byte & 0x1F))
    case 0xC4,
         0xD9:
      return length(1).flatMap { scalar(2 + $0) }
    case 0xC5,
         0xDA:
      return length(2).flatMap { scalar(3 + $0) }
    case 0xC6,
         0xDB:
      return length(4).flatMap { scalar(5 + $0) }
    case 0xC7:
      return length(1).flatMap { scalar(3 + $0) }
    case 0xC8:
      return length(2).flatMap { scalar(4 + $0) }
    case 0xC9:
      return length(4).flatMap { scalar(6 + $0) }
    case 0xCC,
         0xD0:
      return scalar(2)
    case 0xCD,
         0xD1:
      return scalar(3)
    case 0xCA,
         0xCE,
         0xD2:
      return scalar(5)
    case 0xCB,
         0xCF,
         0xD3:
      return scalar(9)
    case 0xD4:
      return scalar(3)
    case 0xD5:
      return scalar(4)
    case 0xD6:
      return scalar(6)
    case 0xD7:
      return scalar(10)
    case 0xD8:
      return scalar(18)
    case 0xDC:
      return length(2).map { (3, $0) }
    case 0xDD:
      return length(4).map { (5, $0) }
    case 0xDE:
      return length(2).map { (3, $0 * 2) }
    case 0xDF:
      return length(4).map { (5, $0 * 2) }
    default:
      throw Failure("Invalid msgpack byte", byte)
    }
  }

  /// nil for anything but exactly one valid UTF-8 scalar; 0 for no bytes.
  private static func singleScalar(_ bytes: UnsafeRawBufferPointer) -> UInt32? {
    guard let first = bytes.first else {
      return 0
    }
    if first < 0x80 {
      return bytes.count == 1 ? UInt32(first) : nil
    }
    guard bytes.count <= 4 else {
      return nil
    }
    var iterator = bytes.makeIterator()
    var parser = Unicode.UTF8.ForwardParser()
    guard
      case let .valid(encoded) = parser.parseScalar(from: &iterator),
      case .emptyInput = parser.parseScalar(from: &iterator)
    else {
      return nil
    }
    return Unicode.UTF8.decode(encoded).value
  }

  mutating func readMessage() throws -> Value {
    let start = position
    guard
      try readArrayHeaderIfPresent() == 3,
      try readUnsignedIfPresent() == 2,
      try readStringIfEqual("redraw"),
      let batchesCount = try readArrayHeaderIfPresent()
    else {
      position = start
      return try readValue()
    }

    var batches = [Value]()
    batches.reserveCapacity(batchesCount)
    for _ in 0 ..< batchesCount {
      try batches.append(readRedrawBatch())
    }
    return .array([.integer(2), .string("redraw"), .array(batches)])
  }

  mutating func readValue() throws -> Value {
    let byte = try readByte()
    switch byte {
    case 0x00 ... 0x7F:
      return .integer(Int(byte))
    case 0x80 ... 0x8F:
      return try readMap(count: Int(byte & 0x0F))
    case 0x90 ... 0x9F:
      return try readArray(count: Int(byte & 0x0F))
    case 0xA0 ... 0xBF:
      return try .string(readString(count: Int(byte & 0x1F)))
    case 0xC0:
      return .nil
    case 0xC2:
      return .boolean(false)
    case 0xC3:
      return .boolean(true)
    case 0xC4:
      return try .binary(readData(count: Int(readBigEndian(UInt8.self))))
    case 0xC5:
      return try .binary(readData(count: Int(readBigEndian(UInt16.self))))
    case 0xC6:
      return try .binary(readData(count: Int(readBigEndian(UInt32.self))))
    case 0xC7:
      return try readExt(count: Int(readBigEndian(UInt8.self)))
    case 0xC8:
      return try readExt(count: Int(readBigEndian(UInt16.self)))
    case 0xC9:
      return try readExt(count: Int(readBigEndian(UInt32.self)))
    case 0xCA:
      return try .float(Double(Float(bitPattern: readBigEndian(UInt32.self))))
    case 0xCB:
      return try .float(Double(bitPattern: readBigEndian(UInt64.self)))
    case 0xCC:
      return try .integer(Int(readBigEndian(UInt8.self)))
    case 0xCD:
      return try .integer(Int(readBigEndian(UInt16.self)))
    case 0xCE:
      return try .integer(Int(readBigEndian(UInt32.self)))
    case 0xCF:
      return try .integer(Int(truncatingIfNeeded: readBigEndian(UInt64.self)))
    case 0xD0:
      return try .integer(Int(Int8(bitPattern: readBigEndian(UInt8.self))))
    case 0xD1:
      return try .integer(Int(Int16(bitPattern: readBigEndian(UInt16.self))))
    case 0xD2:
      return try .integer(Int(Int32(bitPattern: readBigEndian(UInt32.self))))
    case 0xD3:
      return try .integer(Int(Int64(bitPattern: readBigEndian(UInt64.self))))
    case 0xD4:
      return try readExt(count: 1)
    case 0xD5:
      return try readExt(count: 2)
    case 0xD6:
      return try readExt(count: 4)
    case 0xD7:
      return try readExt(count: 8)
    case 0xD8:
      return try readExt(count: 16)
    case 0xD9:
      return try .string(readString(count: Int(readBigEndian(UInt8.self))))
    case 0xDA:
      return try .string(readString(count: Int(readBigEndian(UInt16.self))))
    case 0xDB:
      return try .string(readString(count: Int(readBigEndian(UInt32.self))))
    case 0xDC:
      return try readArray(count: Int(readBigEndian(UInt16.self)))
    case 0xDD:
      return try readArray(count: Int(readBigEndian(UInt32.self)))
    case 0xDE:
      return try readMap(count: Int(readBigEndian(UInt16.self)))
    case 0xDF:
      return try readMap(count: Int(readBigEndian(UInt32.self)))
    case 0xE0 ... 0xFF:
      return .integer(Int(Int8(bitPattern: byte)))
    default:
      throw Failure("Invalid msgpack byte", byte)
    }
  }

  /// One [name, event, event, ...] batch.
  private mutating func readRedrawBatch() throws -> Value {
    let start = position
    guard
      let count = try readArrayHeaderIfPresent(),
      count >= 1,
      try readStringIfEqual("grid_line")
    else {
      position = start
      return try readValue()
    }

    var items = [Value]()
    items.reserveCapacity(count)
    items.append(.string("grid_line"))
    for _ in 1 ..< count {
      try items.append(readGridLineEvent())
    }
    return .array(items)
  }

  /// One grid_line event: [grid, row, colStart, cells, wrap].
  private mutating func readGridLineEvent() throws -> Value {
    let start = position
    guard try readArrayHeaderIfPresent() == 5 else {
      position = start
      return try readValue()
    }

    let grid = try readValue()
    let row = try readValue()
    let colStart = try readValue()
    let cellsStart = position
    let cells: Value
    if let runs = try readCellRunsIfPresent() {
      cells = .cellRuns(runs)
    } else {
      position = cellsStart
      cells = try readValue()
    }
    let wrap = try readValue()
    return .array([grid, row, colStart, cells, wrap])
  }

  /// nil when any entry is not [text], [text, hl] or [text, hl, repeat], so
  /// the caller can fall back rather than invent data.
  private mutating func readCellRunsIfPresent() throws -> [RawCellRun]? {
    guard let count = try readArrayHeaderIfPresent() else {
      return nil
    }
    var runs = [RawCellRun]()
    runs.reserveCapacity(count)
    for _ in 0 ..< count {
      guard
        let size = try readArrayHeaderIfPresent(),
        (1 ... 3).contains(size),
        let text = try readCellTextIfPresent()
      else {
        return nil
      }
      var highlightID: Int?
      var repeatCount: Int?
      if size > 1 {
        guard let value = try readUnsignedIfPresent() else {
          return nil
        }
        highlightID = value
      }
      if size > 2 {
        guard let value = try readUnsignedIfPresent() else {
          return nil
        }
        repeatCount = value
      }
      runs.append(.init(text: text, highlightID: highlightID, repeatCount: repeatCount))
    }
    return runs
  }

  /// A single scalar is read straight from the bytes, the common case, so no
  /// String is made for it.
  private mutating func readCellTextIfPresent() throws -> RawCellRun.Text? {
    guard let count = try readStringHeaderIfPresent() else {
      return nil
    }
    let text = try take(count)
    if let scalar = Self.singleScalar(text) {
      return .scalar(scalar)
    }
    return .init(String(decoding: text, as: UTF8.self))
  }

  private mutating func readArray(count: Int) throws -> Value {
    var values = [Value]()
    values.reserveCapacity(count)
    for _ in 0 ..< count {
      try values.append(readValue())
    }
    return .array(values)
  }

  private mutating func readMap(count: Int) throws -> Value {
    var dictionary = [Value: Value](minimumCapacity: count)
    for _ in 0 ..< count {
      let key = try readValue()
      dictionary[key] = try readValue()
    }
    return .dictionary(dictionary)
  }

  private mutating func readExt(count: Int) throws -> Value {
    let type = try Int8(bitPattern: readBigEndian(UInt8.self))
    return try .ext(type: type, data: readData(count: count))
  }

  private mutating func readString(count: Int) throws -> String {
    try String(decoding: take(count), as: UTF8.self)
  }

  private mutating func readData(count: Int) throws -> Data {
    try Data(take(count))
  }

  /// Consumes nothing unless the next value is an array.
  private mutating func readArrayHeaderIfPresent() throws -> Int? {
    switch try peekByte() {
    case 0x90 ... 0x9F:
      position += 1
      return Int(bytes[position - 1] & 0x0F)

    case 0xDC:
      position += 1
      return try Int(readBigEndian(UInt16.self))

    case 0xDD:
      position += 1
      return try Int(readBigEndian(UInt32.self))

    default:
      return nil
    }
  }

  /// Consumes nothing unless the next value is a string.
  private mutating func readStringHeaderIfPresent() throws -> Int? {
    let byte = try peekByte()
    switch byte {
    case 0xA0 ... 0xBF:
      position += 1
      return Int(byte & 0x1F)

    case 0xD9:
      position += 1
      return try Int(readBigEndian(UInt8.self))

    case 0xDA:
      position += 1
      return try Int(readBigEndian(UInt16.self))

    case 0xDB:
      position += 1
      return try Int(readBigEndian(UInt32.self))

    default:
      return nil
    }
  }

  /// Consumes nothing unless the next value is that exact string.
  private mutating func readStringIfEqual(_ expected: StaticString) throws -> Bool {
    let start = position
    guard
      let count = try readStringHeaderIfPresent(),
      count == expected.utf8CodeUnitCount
    else {
      position = start
      return false
    }
    let text = try take(count)
    guard memcmp(text.baseAddress!, expected.utf8Start, count) == 0 else {
      position = start
      return false
    }
    return true
  }

  /// Consumes nothing unless the next value is a non-negative integer.
  private mutating func readUnsignedIfPresent() throws -> Int? {
    let start = position
    switch try peekByte() {
    case 0x00 ... 0x7F,
         0xCC ... 0xCF,
         0xD0 ... 0xD3:
      guard case let .integer(value) = try readValue(), value >= 0 else {
        position = start
        return nil
      }
      return value

    default:
      return nil
    }
  }

  private func peekByte() throws -> UInt8 {
    guard position < bytes.count else {
      throw Failure("Truncated msgpack message")
    }
    return bytes[position]
  }

  private mutating func readByte() throws -> UInt8 {
    let byte = try peekByte()
    position += 1
    return byte
  }

  private mutating func readBigEndian<T: FixedWidthInteger>(_: T.Type) throws -> T {
    let size = MemoryLayout<T>.size
    let value = try take(size).loadUnaligned(as: T.self)
    return T(bigEndian: value)
  }

  private mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
    guard count <= bytes.count - position else {
      throw Failure("Truncated msgpack message")
    }
    defer { position += count }
    return .init(rebasing: bytes[position ..< position + count])
  }
}
