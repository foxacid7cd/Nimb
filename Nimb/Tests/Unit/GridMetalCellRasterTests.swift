// SPDX-License-Identifier: MIT

@testable import NimbRendering
import CoreGraphics
import Testing

/// Checks the characters Nimb draws itself against what Unicode calls them.
struct GridMetalCellRasterTests {
  private struct Bitmap {
    static let width = 18
    static let height = 36

    /// Rows from the top, 0 to 1.
    var ink: [[Double]]

    var coverage: Double {
      ink.joined().reduce(0, +) / Double(Self.width * Self.height)
    }

    var isTouchingLeft: Bool {
      ink.contains { $0[0] > 0.5 }
    }

    var isTouchingRight: Bool {
      ink.contains { $0[Self.width - 1] > 0.5 }
    }

    var isTouchingTop: Bool {
      ink[0].contains { $0 > 0.5 }
    }

    var isTouchingBottom: Bool {
      ink[Self.height - 1].contains { $0 > 0.5 }
    }

    init(_ scalar: UInt32) throws {
      var bytes = [UInt8](repeating: 0, count: Self.width * Self.height)
      try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
          data: buffer.baseAddress,
          width: Self.width,
          height: Self.height,
          bitsPerComponent: 8,
          bytesPerRow: Self.width,
          space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue,
        ))
        GridMetalCellRaster.draw(scalar, width: Self.width, height: Self.height, scale: 2, in: context)
      }
      // The raster has y down, in a bitmap that has it up.
      ink = (0 ..< Self.height).reversed().map { y in
        (0 ..< Self.width).map { Double(bytes[y * Self.width + $0]) / 255 }
      }
    }

    func coverage(columns: Range<Int>, rows: Range<Int>) -> Double {
      rows.map { ink[$0][columns].reduce(0, +) }.reduce(0, +) / Double(columns.count * rows.count)
    }
  }

  private static func scalars(_ range: ClosedRange<UInt32>, where condition: (String) -> Bool) -> [UInt32] {
    range.filter { condition(name(of: $0)) }
  }

  private static func name(of scalar: UInt32) -> String {
    Unicode.Scalar(scalar)?.properties.name ?? ""
  }

  @Test(arguments: scalars(0x2500 ... 0x257F) { !$0.contains("DASH") && !$0.contains("DIAGONAL") })
  func `a box drawing character reaches the edges it is named after`(scalar: UInt32) throws {
    let words = Set(Self.name(of: scalar).split(separator: " "))
    let bitmap = try Bitmap(scalar)
    #expect(bitmap.isTouchingLeft == !words.isDisjoint(with: ["LEFT", "HORIZONTAL"]))
    #expect(bitmap.isTouchingRight == !words.isDisjoint(with: ["RIGHT", "HORIZONTAL"]))
    #expect(bitmap.isTouchingTop == !words.isDisjoint(with: ["UP", "VERTICAL"]))
    #expect(bitmap.isTouchingBottom == !words.isDisjoint(with: ["DOWN", "VERTICAL"]))
  }

  @Test(arguments: scalars(0x2500 ... 0x257F) { $0.contains("DASH") })
  func `a dashed line has as many dashes as its name says`(scalar: UInt32) throws {
    let name = Self.name(of: scalar)
    let bitmap = try Bitmap(scalar)
    let isHorizontal = name.contains("HORIZONTAL")
    let line = isHorizontal
      ? (0 ..< Bitmap.width).map { x in bitmap.ink.contains { $0[x] > 0.5 } }
      : bitmap.ink.map { $0.contains { $0 > 0.5 } }
    let dashes = zip([false] + line, line).count { !$0 && $1 }
    #expect(dashes == (name.contains("QUADRUPLE") ? 4 : name.contains("TRIPLE") ? 3 : 2), "\(name)")
  }

  @Test func `an undercurl runs on from one cell into the next`() throws {
    let cells = try GridMetalCellRaster.undercurls.map { try Bitmap($0) }
    func height(of bitmap: Bitmap, column: Int) -> Double {
      let ink = bitmap.ink.map { $0[column] }
      return zip(ink.indices, ink).reduce(0) { $0 + Double($1.0) * $1.1 } / ink.reduce(0, +)
    }
    for (cell, next) in [(cells[0], cells[1]), (cells[1], cells[0])] {
      #expect((0 ..< Bitmap.width).allSatisfy { x in cell.ink.contains { $0[x] > 0.2 } })
      #expect(abs(height(of: cell, column: Bitmap.width - 1) - height(of: next, column: 0)) < 0.5)
    }
  }

  @Test func `a heavy line is thicker than a light one`() throws {
    #expect(try Bitmap(0x2501).coverage > Bitmap(0x2500).coverage)
    #expect(try Bitmap(0x2503).coverage > Bitmap(0x2502).coverage)
  }

  @Test(arguments: [(0x2571, false, true), (0x2572, true, false), (0x2573, true, true)] as [(UInt32, Bool, Bool)])
  func `diagonals go from corner to corner`(scalar: UInt32, isFalling: Bool, isRising: Bool) throws {
    let bitmap = try Bitmap(scalar)
    let right = Bitmap.width - 1
    let bottom = Bitmap.height - 1
    #expect((bitmap.ink[0][0] > 0.5) == isFalling)
    #expect((bitmap.ink[bottom][right] > 0.5) == isFalling)
    #expect((bitmap.ink[0][right] > 0.5) == isRising)
    #expect((bitmap.ink[bottom][0] > 0.5) == isRising)
  }

  @Test(arguments: scalars(0x2580 ... 0x259F) { !$0.contains("SHADE") && !$0.hasPrefix("QUADRANT") })
  func `a block fills the part of the cell it is named after`(scalar: UInt32) throws {
    let name = Self.name(of: scalar)
    let words = name.split(separator: " ").map(String.init)
    let eighths = ["ONE": 1, "THREE": 3, "FIVE": 5, "SEVEN": 7]
    let fraction: Double =
      if name == "FULL BLOCK" {
        1
      } else if let eighth = words.lazy.compactMap({ eighths[$0] }).first {
        Double(eighth) / (words.contains("QUARTERS") || words.contains("QUARTER") ? 4 : 8)
      } else {
        words.contains("HALF") ? 0.5 : 0
      }
    let bitmap = try Bitmap(scalar)
    #expect(abs(bitmap.coverage - fraction) < 0.04, "\(name) covers \(bitmap.coverage)")
    if fraction < 1 {
      #expect(bitmap.isTouchingTop != words.contains("LOWER"))
      #expect(bitmap.isTouchingBottom != words.contains("UPPER"))
      #expect(bitmap.isTouchingLeft != words.contains("RIGHT"))
      #expect(bitmap.isTouchingRight != words.contains("LEFT"))
    }
  }

  @Test(arguments: scalars(0x2596 ... 0x259F) { _ in true })
  func `quadrants fill the corners they are named after`(scalar: UInt32) throws {
    let name = Self.name(of: scalar)
    let bitmap = try Bitmap(scalar)
    for (corner, x, y) in [("UPPER LEFT", 0, 0), ("UPPER RIGHT", 1, 0), ("LOWER LEFT", 0, 1), ("LOWER RIGHT", 1, 1)] {
      let columns = x * Bitmap.width / 2 ..< (x + 1) * Bitmap.width / 2
      let rows = y * Bitmap.height / 2 ..< (y + 1) * Bitmap.height / 2
      #expect(bitmap.coverage(columns: columns, rows: rows) == (name.contains(corner) ? 1 : 0), "\(name)")
    }
  }

  @Test(arguments: [(0x2591, 0.25), (0x2592, 0.5), (0x2593, 0.75)] as [(UInt32, Double)])
  func `shades fill evenly`(scalar: UInt32, density: Double) throws {
    let bitmap = try Bitmap(scalar)
    #expect(abs(bitmap.coverage - density) < 0.05)
    let half = Bitmap.height / 2
    #expect(abs(bitmap.coverage(columns: 0 ..< Bitmap.width, rows: 0 ..< half) - density) < 0.15)
  }

  @Test(arguments: [0xE0B0, 0xE0B4] as [UInt32])
  func `a powerline separator points away from its flat side, and its pair the other way`(scalar: UInt32) throws {
    let right = try Bitmap(scalar)
    let left = try Bitmap(scalar + 2)
    let middle = Bitmap.height / 2
    #expect(right.ink.allSatisfy { $0[0] > 0.1 })
    #expect(right.ink[middle][Bitmap.width - 2] > 0.5)
    #expect(right.ink[1][Bitmap.width - 1] == 0)
    for (row, mirrored) in zip(right.ink, left.ink) {
      #expect(zip(row, mirrored.reversed()).allSatisfy { abs($0 - $1) < 0.05 })
    }
    let outline = try Bitmap(scalar + 1)
    #expect(outline.coverage < right.coverage / 2)
    #expect(outline.ink[middle][Bitmap.width / 4] == 0)
  }
}
