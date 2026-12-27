// SPDX-License-Identifier: MIT

import Foundation

/// A buffer, or a tab page, which Neovim names after the buffer in its window.
public protocol BufferNamed {
  var name: String { get }
}

extension Buffer: BufferNamed { }
extension Tabpage: BufferNamed { }

public extension BufferNamed {
  var displayName: String {
    if name.isEmpty {
      return "Untitled"
    }
    if name.hasPrefix("term://") {
      return "Terminal: " + (name.split(separator: ":").last.map(String.init) ?? "")
    }
    return (name as NSString).lastPathComponent
  }

  /// The folder of a file buffer, with the home folder as ~.
  var directory: String? {
    guard !name.isEmpty, !name.contains("://") else {
      return nil
    }
    let directory = (name as NSString).deletingLastPathComponent
    return directory.isEmpty ? nil : (directory as NSString).abbreviatingWithTildeInPath
  }

  var folderName: String? {
    directory.map { ($0 as NSString).lastPathComponent }
  }
}

public extension [Tabpage] {
  /// Their names, followed by the folder where different files share one.
  var labels: [String] {
    let names = Dictionary(grouping: self, by: \.displayName).mapValues { Set($0.map(\.name)) }
    return map { tabpage in
      guard names[tabpage.displayName, default: []].count > 1, let folderName = tabpage.folderName else {
        return tabpage.displayName
      }
      return "\(tabpage.displayName) — \(folderName)"
    }
  }
}

public extension [Buffer] {
  /// The buffers matching `query` as a case-insensitive subsequence of the
  /// name or path, those with the query in their name first.
  func filtered(by query: String) -> [Buffer] {
    let query = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !query.isEmpty else {
      return self
    }
    func rank(_ buffer: Buffer) -> Int? {
      let name = buffer.displayName.lowercased()
      if name.contains(query) {
        return 0
      }
      if Self.isSubsequence(query, of: name) {
        return 1
      }
      return Self.isSubsequence(query, of: buffer.name.lowercased()) ? 2 : nil
    }
    return enumerated()
      .compactMap { index, buffer in rank(buffer).map { (rank: $0, index: index, buffer: buffer) } }
      .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
      .map(\.buffer)
  }

  private static func isSubsequence(_ query: String, of text: String) -> Bool {
    var remaining = query[...]
    for character in text where character == remaining.first {
      remaining = remaining.dropFirst()
      if remaining.isEmpty {
        return true
      }
    }
    return remaining.isEmpty
  }
}
