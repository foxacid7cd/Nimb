// SPDX-License-Identifier: MIT

import AppKit

/// The nimb command bundled in Contents/Resources/bin, linked into /usr/local/bin.
@MainActor
enum CommandLineTool {
  private struct InstallError: LocalizedError {
    var errorDescription: String? = nil
  }

  #if DEBUG
    static let name = "nimb-debug"
  #else
    static let name = "nimb"
  #endif

  static func install() {
    let source = Bundle.main.resourceURL!.appending(path: "bin/nimb").path(percentEncoded: false)
    let destination = "/usr/local/bin/\(name)"
    let alert = NSAlert()
    do {
      if
        FileManager.default.fileExists(atPath: destination),
        (try? FileManager.default.destinationOfSymbolicLink(atPath: destination)) == nil
      {
        throw InstallError(errorDescription: "\(destination) already exists and is not a link.")
      }
      try link(source, at: destination)
      alert.messageText = "Installed the '\(name)' command."
      alert.informativeText = "Open files and folders in Nimb with \(name) [path[:line[:column]] ...]."
    } catch {
      alert.alertStyle = .warning
      alert.messageText = "Could not install the '\(name)' command."
      alert.informativeText = error.localizedDescription
    }
    alert.runModal()
  }

  /// /usr/local/bin belongs to root on a fresh system, so the link is made with
  /// administrator privileges when it cannot be made directly.
  private static func link(_ source: String, at destination: String) throws {
    let directory = (destination as NSString).deletingLastPathComponent
    if FileManager.default.isWritableFile(atPath: directory) {
      try? FileManager.default.removeItem(atPath: destination)
      try FileManager.default.createSymbolicLink(atPath: destination, withDestinationPath: source)
      return
    }
    let command = "mkdir -p \(shellQuoted(directory)) && ln -sfn \(shellQuoted(source)) \(shellQuoted(destination))"
    let script = NSAppleScript(
      source: "do shell script \(appleScriptQuoted(command)) with administrator privileges",
    )
    var errorInfo: NSDictionary?
    script?.executeAndReturnError(&errorInfo)
    if let errorInfo {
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
