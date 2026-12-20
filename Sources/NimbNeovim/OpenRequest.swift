// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

public enum OpenRequest {
  /// A nimb://open URL lists each path, or stdin file, followed by its optional
  /// line, column and wait marker.
  public static func targets(for url: URL) -> [Value] {
    if url.isFileURL {
      return [.string(url.path(percentEncoded: false))]
    }
    guard
      url.scheme == "nimb", url.host() == "open",
      let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    else {
      return []
    }
    var targets = [[Value: Value]]()
    for item in queryItems {
      guard let value = item.value else {
        continue
      }
      switch item.name {
      case "path",
           "stdin":
        targets.append([.string(item.name): .string(value)])

      case "column",
           "line":
        guard !targets.isEmpty, let number = Int(value) else {
          continue
        }
        targets[targets.count - 1][.string(item.name)] = .integer(number)

      case "wait":
        guard !targets.isEmpty else {
          continue
        }
        targets[targets.count - 1][.string(item.name)] = .string(value)

      default:
        break
      }
    }
    return targets.map(Value.dictionary)
  }
}
