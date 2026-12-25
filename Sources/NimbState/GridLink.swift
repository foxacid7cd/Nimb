// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

/// A URL or path in one grid row: marked by Neovim, or found in the text the way
/// terminals find them, so it works in any buffer, terminals included.
public struct GridLink: Equatable {
  public enum Target: Equatable {
    case url(URL)
    /// Not yet checked against the file system.
    case path(String, line: Int?, column: Int?)
  }

  private static let delimiters: Set<Character> = [
    "\"", "'", "`", "<", ">", "(", ")", "[", "]", "{", "}", "|", ",",
  ]
  private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?"]

  public var columns: Range<Int>
  public var target: Target

  /// One that Neovim marks comes before one found in the text.
  public static func find(in layout: GridLayout, at cell: IntegerPoint, appearance: Appearance) -> GridLink? {
    guard (0 ..< layout.rowsCount).contains(cell.row) else {
      return nil
    }
    let cells = Array(layout.cells.rowSlice(cell.row))
    return find(in: cells, at: cell.column, appearance: appearance)
      ?? find(in: cells.map(\.character), at: cell.column)
  }

  /// `characters` has one entry per column, nil for the right half of a wide
  /// character.
  public static func find(in characters: [Character?], at column: Int) -> GridLink? {
    func isPart(_ index: Int) -> Bool {
      // The right half of a wide character goes with the left one.
      guard let character = characters[index] else {
        return index > 0 && isPart(index - 1)
      }
      return !character.isWhitespace && !delimiters.contains(character)
    }

    guard characters.indices.contains(column), isPart(column) else {
      return nil
    }
    var start = column
    while start > 0, isPart(start - 1) {
      start -= 1
    }
    var end = column + 1
    while end < characters.count, isPart(end) {
      end += 1
    }
    while end > start, let last = characters[end - 1], trailingPunctuation.contains(last) {
      end -= 1
    }
    guard column < end else {
      return nil
    }

    let token = String(characters[start ..< end].compactMap(\.self))
    return target(for: token).map { .init(columns: start ..< end, target: $0) }
  }

  /// A link Neovim itself marks, such as the text of one in Markdown.
  public static func find(in cells: [Cell], at column: Int, appearance: Appearance) -> GridLink? {
    func url(_ index: Int) -> String? {
      appearance.highlights[cells[index].highlightID]?.url
    }

    guard cells.indices.contains(column), let marked = url(column), let target = target(forMarked: marked) else {
      return nil
    }
    var start = column
    while start > 0, url(start - 1) == marked {
      start -= 1
    }
    var end = column + 1
    while end < cells.count, url(end) == marked {
      end += 1
    }
    return .init(columns: start ..< end, target: target)
  }

  /// Without a scheme it is a path, which may name a heading after a #.
  static func target(forMarked url: String) -> Target? {
    if url.contains("://") {
      return target(for: url)
    }
    let path = String(url.prefix { $0 != "#" })
    return path.isEmpty ? nil : .path(path.removingPercentEncoding ?? path, line: nil, column: nil)
  }

  static func target(for token: String) -> Target? {
    if let separator = token.range(of: "://") {
      let scheme = token[..<separator.lowerBound]
      // A click opens it, so only schemes that cannot reach into other apps.
      guard let url = URL(string: token) else {
        return nil
      }
      switch scheme.lowercased() {
      case "ftp",
           "http",
           "https":
        return .url(url)
      case "file":
        return .path(url.path(percentEncoded: false), line: nil, column: nil)
      default:
        return nil
      }
    }

    // file:line or file:line:column, as compilers and grep print them.
    var parts = token.split(separator: ":", omittingEmptySubsequences: false)
    var numbers = [Int]()
    while parts.count > 1, numbers.count < 2, let number = Int(parts[parts.count - 1]) {
      numbers.insert(number, at: 0)
      parts.removeLast()
    }
    let path = parts.joined(separator: ":")
    guard path.contains("/") || path.hasPrefix("~") || hasExtension(path) else {
      return nil
    }
    return .path(path, line: numbers.first, column: numbers.count > 1 ? numbers[1] : nil)
  }

  private static func hasExtension(_ name: some StringProtocol) -> Bool {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
      return false
    }
    let fileExtension = name[name.index(after: dot)...]
    return (1 ... 10).contains(fileExtension.count) && fileExtension.allSatisfy { $0.isLetter || $0.isNumber }
  }
}
