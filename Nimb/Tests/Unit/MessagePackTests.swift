// SPDX-License-Identifier: MIT

import NimbCore
import XCTest

final class MessagePackTests: XCTestCase {
  private static let integers: [Int] = [
    0, 1, 127, 128, 255, 256, 65535, 65536, Int(UInt32.max), Int(UInt32.max) + 1, .max,
    -1, -32, -33, -128, -129, -32768, -32769, Int(Int32.min), Int(Int32.min) - 1, .min,
  ]

  private static let redrawBatches: [Value] = [
    .array([.string("grid_resize"), .array([.integer(1), .integer(80), .integer(24)])]),
    .array([.string("grid_line"), .array([
      .integer(1),
      .integer(3),
      .integer(0),
      .array([
        .array([.string("a"), .integer(1), .integer(3)]),
        .array([.string("")]),
        .array([.string("😀"), .integer(2)]),
        .array([.string("e\u{301}")]),
      ]),
      .boolean(false),
    ])]),
  ]

  private static let redraw: Value = .array([.integer(2), .string("redraw"), .array(redrawBatches)])

  func testRoundTripsEveryKind() throws {
    let longString = String(repeating: "ж", count: 40000)
    let value: Value = .array([
      .nil,
      .boolean(true),
      .boolean(false),
      .float(1.5),
      .float(-0.25),
      .string(""),
      .string("redraw"),
      .string(String(repeating: "a", count: 31)),
      .string(String(repeating: "b", count: 32)),
      .string(String(repeating: "c", count: 255)),
      .string(String(repeating: "d", count: 256)),
      .string(longString),
      .binary(Data()),
      .binary(Data(repeating: 7, count: 300)),
      .binary(Data(repeating: 8, count: 70000)),
      .ext(type: 1, data: Data([1, 2, 3, 4])),
      .ext(type: -2, data: Data([5])),
      .ext(type: 3, data: Data(repeating: 9, count: 3)),
      .ext(type: 4, data: Data(repeating: 9, count: 400)),
      .array([]),
      .array((0 ..< 20).map { .integer($0) }),
      .dictionary([:]),
      .dictionary([.string("a"): .integer(1), .integer(2): .array([.nil])]),
      .dictionary(Dictionary(uniqueKeysWithValues: (0 ..< 20).map { (Value.integer($0), Value.string("\($0)")) })),
    ] + Self.integers.map { .integer($0) })

    XCTAssertEqual(try Unpacker().unpack(Packer().pack(value)), [value])
  }

  func testRoundTripsLengthsOfEverySize() throws {
    let value: Value = .array([
      .array((0 ..< 70000).map { .integer($0) }),
      .dictionary(Dictionary(uniqueKeysWithValues: (0 ..< 70000).map { (Value.integer($0), Value.boolean(true)) })),
      .string(String(repeating: "a", count: 70000)),
    ] + [1, 2, 4, 8, 16, 17, 300, 70000].map { .ext(type: 5, data: Data(repeating: 1, count: $0)) })

    XCTAssertEqual(try Unpacker().unpack(Packer().pack(value)), [value])
  }

  func testPacksCellRunsTheWayTheyCame() throws {
    let data = Packer().pack(Self.redraw)
    let decoded = try XCTUnwrap(Unpacker().unpack(data).first)
    XCTAssertNotEqual(decoded, Self.redraw)
    XCTAssertEqual(Packer().pack(decoded), data)
  }

  func testDecodesSinglePrecisionFloats() throws {
    let data = Data([0xCA] + withUnsafeBytes(of: Float(2.5).bitPattern.bigEndian) { Array($0) })
    XCTAssertEqual(try Unpacker().unpack(data), [.float(2.5)])
  }

  func testSplitsMessagesAtAnyByte() throws {
    let messages: [Value] = [Self.redraw, .array([.integer(1), .integer(7), .nil, .string("ok")]), Self.redraw]
    let packer = Packer()
    let data = messages.reduce(into: Data()) { $0.append(packer.pack($1)) }

    let whole = try Unpacker().unpack(data)
    XCTAssertEqual(whole.count, 3)
    XCTAssertEqual(whole[1], messages[1])

    let unpacker = Unpacker()
    var decoded = [Value]()
    for byte in data {
      try decoded.append(contentsOf: unpacker.unpack(Data([byte])))
    }
    XCTAssertEqual(decoded, whole)
  }

  func testDecodesGridLineCellsIntoRuns() throws {
    let decoded = try XCTUnwrap(Unpacker().unpack(Packer().pack(Self.redraw)).first)
    guard
      case let .array(message) = decoded,
      case let .array(batches) = message[2],
      case let .array(gridLine) = batches[1],
      case let .array(event) = gridLine[1],
      case let .cellRuns(runs) = event[3]
    else {
      return XCTFail("Expected grid_line cell runs in \(decoded)")
    }
    XCTAssertEqual(runs, [
      .init(text: .scalar(UInt32(("a" as Unicode.Scalar).value)), highlightID: 1, repeatCount: 3),
      .init(text: .scalar(0)),
      .init(text: .scalar(0x1F600), highlightID: 2),
      .init(text: .cluster("e\u{301}")),
    ])
    XCTAssertEqual(batches[0], Self.redrawBatches[0])
  }

  func testKeepsMalformedGridLineCellsGeneric() throws {
    let cells: Value = .array([.array([.integer(5)])])
    let message: Value = .array([.integer(2), .string("redraw"), .array([
      .array([.string("grid_line"), .array([.integer(1), .integer(0), .integer(0), cells, .boolean(false)])]),
    ])])
    XCTAssertEqual(try Unpacker().unpack(Packer().pack(message)), [message])
  }

  func testRejectsInvalidBytes() {
    XCTAssertThrowsError(try Unpacker().unpack(Data([0xC1])))
  }
}
