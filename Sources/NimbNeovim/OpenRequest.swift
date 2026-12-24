// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

/// What Finder or the nimb command asks to open.
public struct OpenRequest: Equatable, Sendable {
  /// The directory only the user can write to, unlike what TMPDIR may name.
  private static var temporaryDirectory: String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
    guard count > 0 else {
      return NSTemporaryDirectory()
    }
    // The count includes the terminating null.
    return String(decoding: buffer.prefix(count - 1).map(UInt8.init(bitPattern:)), as: UTF8.self)
  }

  /// Paths, or dictionaries with a path or stdin file and its optional line,
  /// column and wait marker.
  public var targets = [Value]()
  /// Ex commands to run once those are open.
  public var commands = [String]()
  public var isDiff = false
  public var opensNewWindow = false
  /// What a Neovim started for the request runs with.
  public var arguments = [String]()
  public var environment: [String: String]? = nil
  public var workingDirectory: String? = nil

  private var isOnlyTargets: Bool {
    var other = OpenRequest()
    other.targets = targets
    return self == other
  }

  public init() { }

  /// Files opened together make one request.
  public static func requests(for urls: [URL]) -> [OpenRequest] {
    var requests = [OpenRequest]()
    for request in urls.compactMap(request(for:)) {
      if let last = requests.last, last.isOnlyTargets, request.isOnlyTargets {
        requests[requests.count - 1].targets += request.targets
      } else {
        requests.append(request)
      }
    }
    return requests
  }

  /// A web page can link to a nimb URL, so one may name a path to open and no
  /// more. The nimb command leaves the rest in a file such a page cannot write.
  private static func request(for url: URL) -> OpenRequest? {
    var request = OpenRequest()
    if url.isFileURL {
      request.targets = [.string(url.path(percentEncoded: false))]
      return request
    }
    guard
      url.scheme == "nimb", url.host() == "open",
      let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    else {
      return nil
    }
    if let path = queryItems.first(where: { $0.name == "request" })?.value {
      guard let fields = takeFields(at: path) else {
        return nil
      }
      for (name, value) in fields {
        request.add(name, value)
      }
    } else {
      for item in queryItems where ["path", "line", "column"].contains(item.name) {
        request.add(item.name, item.value ?? "")
      }
    }
    return request == .init() ? nil : request
  }

  private static func takeFields(at path: String) -> [(name: String, value: String)]? {
    let prefix = temporaryDirectory + "nimb-request."
    guard
      path.hasPrefix(prefix), !path.dropFirst(prefix.count).contains("/"),
      let data = FileManager.default.contents(atPath: path)
    else {
      return nil
    }
    try? FileManager.default.removeItem(atPath: path)
    return data.split(separator: 0).compactMap { field in
      let parts = String(decoding: field, as: UTF8.self).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
    }
  }

  private mutating func add(_ name: String, _ value: String) {
    switch name {
    case "path",
         "stdin":
      targets.append([.string(name): .string(value)])

    case "column",
         "line":
      if let number = Int(value) {
        addToLastTarget(name, .integer(number))
      }

    case "wait":
      addToLastTarget(name, .string(value))

    case "command":
      commands.append(value)

    case "diff":
      isDiff = true

    case "new-window":
      opensNewWindow = true

    case "argument":
      arguments.append(value)

    case "directory":
      workingDirectory = value

    case "environment":
      let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      if parts.count == 2 {
        environment = environment ?? [:]
        environment![String(parts[0])] = String(parts[1])
      }

    default:
      break
    }
  }

  private mutating func addToLastTarget(_ name: String, _ value: Value) {
    guard case var .dictionary(target)? = targets.last else {
      return
    }
    target[.string(name)] = value
    targets[targets.count - 1] = .dictionary(target)
  }
}
