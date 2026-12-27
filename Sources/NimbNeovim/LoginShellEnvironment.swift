// SPDX-License-Identifier: MIT

import Foundation

/// The environment the login shell sets up, so Neovim starts without a shell
/// in between. Kept on disk and refreshed in the background, so a launch runs
/// no shell at all unless one of its startup files changed since.
enum LoginShellEnvironment {
  private struct Cache: Codable {
    var shell: String
    var base: [String: String]
    var environment: [String: String]
    var capturedAt: Date
  }

  private static let marker = "NIMB_LOGIN_SHELL_ENVIRONMENT"
  private static let inheritedVariables: Set = ["HOME", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR", "USER"]

  static var defaultCacheURL: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appending(path: Bundle.main.bundleIdentifier ?? "Nimb")
      .appending(path: "login-shell-environment.json")
  }

  /// What a terminal hands a login shell, which does not set all of it itself.
  /// More of the application's environment would differ between launches and miss the cache.
  static func base(for shell: String, from environment: [String: String]) -> [String: String] {
    var base = environment.filter { inheritedVariables.contains($0.key) }
    base["SHELL"] = shell
    return base
  }

  /// The shell starts from base. Nil when the shell fails, which leaves
  /// starting Neovim through it to the caller.
  static func resolve(
    shell: String,
    base: [String: String],
    cacheURL: URL = defaultCacheURL,
  ) async
  -> [String: String]? {
    if
      let cache = loadCache(at: cacheURL),
      cache.shell == shell,
      cache.base == base,
      !startupFilesChanged(since: cache.capturedAt, environment: cache.environment)
    {
      Task.detached(priority: .background) {
        let capturedAt = Date.now
        if let environment = capture(shell: shell, base: base) {
          saveCache(.init(shell: shell, base: base, environment: environment, capturedAt: capturedAt), at: cacheURL)
        }
      }
      return cache.environment
    }

    let capturedAt = Date.now
    let environment = await Task.detached(priority: .userInitiated) {
      capture(shell: shell, base: base)
    }.value
    if let environment {
      saveCache(.init(shell: shell, base: base, environment: environment, capturedAt: capturedAt), at: cacheURL)
    }
    return environment
  }

  /// The marker comes first so whatever a startup file prints is skipped.
  private static func capture(shell: String, base: [String: String]) -> [String: String]? {
    let process = Process()
    process.executableURL = URL(filePath: shell)
    process.arguments = ["-l", "-c", "/usr/bin/printf '%s\\0' \(marker); exec /usr/bin/env -0"]
    process.environment = base
    process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let output = Pipe()
    process.standardOutput = output

    let timeout = DispatchWorkItem { [process] in
      if process.isRunning {
        process.terminate()
      }
    }
    do {
      try process.run()
    } catch {
      return nil
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timeout.cancel()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      return nil
    }

    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
      .map { String(decoding: $0, as: UTF8.self) }
    guard let markerIndex = fields.lastIndex(where: { $0.hasSuffix(marker) }) else {
      return nil
    }
    var environment = [String: String]()
    for field in fields[(markerIndex + 1)...] {
      guard let separator = field.firstIndex(of: "=") else {
        continue
      }
      environment[String(field[..<separator])] = String(field[field.index(after: separator)...])
    }
    // The path of env itself, not of anything Neovim runs.
    environment["_"] = nil
    return environment.isEmpty ? nil : environment
  }

  /// The files bash, zsh and fish read as login shells. One sourced from
  /// another, such as a version manager's, is caught by the background refresh.
  private static func startupFilesChanged(since date: Date, environment: [String: String]) -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    let zdotdir = environment["ZDOTDIR"] ?? home
    let xdgConfig = environment["XDG_CONFIG_HOME"] ?? "\(home)/.config"
    var paths = [
      "/etc/zshenv", "/etc/zprofile", "/etc/zlogin", "/etc/profile", "/etc/bashrc",
      "\(home)/.zshenv", "\(zdotdir)/.zshenv", "\(zdotdir)/.zprofile", "\(zdotdir)/.zlogin",
      "\(home)/.bash_profile", "\(home)/.bash_login", "\(home)/.profile",
      "\(xdgConfig)/fish/config.fish", "\(xdgConfig)/fish/conf.d",
    ]
    if let fishFiles = try? FileManager.default.contentsOfDirectory(atPath: "\(xdgConfig)/fish/conf.d") {
      paths += fishFiles.map { "\(xdgConfig)/fish/conf.d/\($0)" }
    }
    return paths.contains { path in
      guard let modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date else {
        return false
      }
      return modified >= date
    }
  }

  private static func loadCache(at url: URL) -> Cache? {
    guard let data = try? Data(contentsOf: url) else {
      return nil
    }
    return try? JSONDecoder().decode(Cache.self, from: data)
  }

  /// Readable by the user alone: the environment can carry tokens.
  private static func saveCache(_ cache: Cache, at url: URL) {
    guard let data = try? JSONEncoder().encode(cache) else {
      return
    }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: url.path(percentEncoded: false),
      contents: data,
      attributes: [.posixPermissions: 0o600],
    )
  }
}
