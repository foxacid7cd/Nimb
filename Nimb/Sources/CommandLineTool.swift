// SPDX-License-Identifier: MIT

import AppKit

/// The nimb command bundled in Contents/Resources/bin, linked into /usr/local/bin.
@MainActor
enum CommandLineTool {
  enum Status: Equatable {
    case notInstalled
    case installed
    /// A link to some other copy of Nimb.
    case linkedElsewhere
    /// A file of another program's.
    case occupied
  }

  private struct InstallError: LocalizedError {
    var errorDescription: String? = nil
  }

  #if DEBUG
    static let name = "nimb-debug"
  #else
    static let name = "nimb"
  #endif

  static let directory = "/usr/local/bin"
  static let destination = "\(directory)/\(name)"

  static var status: Status {
    let fileManager = FileManager.default
    if let target = try? fileManager.destinationOfSymbolicLink(atPath: destination) {
      return target == source ? .installed : .linkedElsewhere
    }
    return fileManager.fileExists(atPath: destination) ? .occupied : .notInstalled
  }

  private static var source: String {
    Bundle.main.resourceURL!.appending(path: "bin/nimb").path(percentEncoded: false)
  }

  static func install() throws {
    guard status != .occupied else {
      throw InstallError(errorDescription: "\(destination) belongs to another program.")
    }
    try perform(
      shell: "mkdir -p \(shellQuoted(directory)) && ln -sfn \(shellQuoted(source)) \(shellQuoted(destination))",
    ) {
      try? FileManager.default.removeItem(atPath: destination)
      try FileManager.default.createSymbolicLink(atPath: destination, withDestinationPath: source)
    }
  }

  static func uninstall() throws {
    guard status == .installed || status == .linkedElsewhere else {
      return
    }
    try perform(shell: "rm -f \(shellQuoted(destination))") {
      try FileManager.default.removeItem(atPath: destination)
    }
  }

  /// /usr/local/bin belongs to root on a fresh system, so the change is made
  /// with administrator privileges when it cannot be made directly.
  private static func perform(shell command: String, directly: () throws -> Void) throws {
    if FileManager.default.isWritableFile(atPath: directory) {
      try directly()
      return
    }
    let script = NSAppleScript(
      source: "do shell script \(appleScriptQuoted(command)) with administrator privileges",
    )
    var errorInfo: NSDictionary?
    script?.executeAndReturnError(&errorInfo)
    if let errorInfo {
      // -128: the user cancelled the password prompt.
      if errorInfo[NSAppleScript.errorNumber] as? Int == -128 {
        return
      }
      throw InstallError(errorDescription: errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)")
    }
  }

  private static func shellQuoted(_ string: String) -> String {
    "'" + string.replacing("'", with: "'\\''") + "'"
  }

  private static func appleScriptQuoted(_ string: String) -> String {
    "\"" + string.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
  }
}
