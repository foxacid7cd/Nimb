// SPDX-License-Identifier: MIT

@testable import NimbNeovim
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
final class LoginShellEnvironmentTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString)")

  private var shell: String {
    directory.appending(path: "shell").path(percentEncoded: false)
  }

  private var cacheURL: URL {
    directory.appending(path: "cache/environment.json")
  }

  private var startsCount: Int {
    let log = try? String(contentsOf: directory.appending(path: "starts"), encoding: .utf8)
    return log?.split(separator: "\n").count ?? 0
  }

  init() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
  }

  @Test func `the environment is what the shell exports, without what it prints`() async throws {
    try installShell("echo 'Welcome!'; export FROM_PROFILE='a=b\nc'; export BASE=\"$BASE changed\"")
    let environment = try #require(await resolve(["BASE": "base"]))
    #expect(environment["FROM_PROFILE"] == "a=b\nc")
    #expect(environment["BASE"] == "base changed")
    #expect(environment["_"] == nil)
    #expect(!environment.keys.contains { $0.contains("Welcome") })
  }

  @Test func `the shell gets what a terminal gives it, and passes it on`() async throws {
    try installShell("")
    let base = LoginShellEnvironment.base(for: shell, from: [
      "SHELL": "/bin/other",
      "USER": "user",
      "TMPDIR": "/tmp/user/",
      "SSH_AUTH_SOCK": "/tmp/agent",
      "XPC_SERVICE_NAME": "application.nimb.1.2",
    ])
    let environment = try #require(await resolve(base))
    #expect(environment["SHELL"] == shell)
    #expect(environment["USER"] == "user")
    #expect(environment["TMPDIR"] == "/tmp/user/")
    #expect(environment["SSH_AUTH_SOCK"] == "/tmp/agent")
    #expect(environment["XPC_SERVICE_NAME"] == nil)
  }

  @Test func `a shell that fails or is not there gives nothing, and nothing is kept`() async throws {
    #expect(await resolve() == nil)
    try installShell("exit 1")
    #expect(await resolve() == nil)
    #expect(!FileManager.default.fileExists(atPath: cacheURL.path(percentEncoded: false)))
  }

  @Test func `the environment is kept for the next start, for the user only`() async throws {
    try installShell("export NAME=kept")
    #expect(await resolve()?["NAME"] == "kept")
    let attributes = try FileManager.default.attributesOfItem(atPath: cacheURL.path(percentEncoded: false))
    #expect(attributes[.posixPermissions] as? Int == 0o600)

    // Fails from now on, so the refresh in the background changes nothing.
    try installShell("exit 1")
    #expect(await resolve()?["NAME"] == "kept")
    #expect(await resolve(["OTHER": "base"]) == nil)
  }

  @Test func `a startup file changed since runs the shell again`() async throws {
    try installShell("export ZDOTDIR='\(directory.path(percentEncoded: false))'")
    _ = await resolve()
    #expect(startsCount == 1)

    try "".write(to: directory.appending(path: ".zprofile"), atomically: true, encoding: .utf8)
    _ = await resolve()
    #expect(startsCount == 2)
  }

  private func resolve(_ base: [String: String] = [:]) async -> [String: String]? {
    await LoginShellEnvironment.resolve(shell: shell, base: base, cacheURL: cacheURL)
  }

  /// A shell whose startup files hold `profile`.
  private func installShell(_ profile: String) throws {
    let script = """
    #!/bin/sh
    echo start >> '\(directory.path(percentEncoded: false))/starts'
    [ "$1 $2" = "-l -c" ] || exit 2
    \(profile)
    eval "$3"
    """
    try script.write(toFile: shell, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell)
  }
}
