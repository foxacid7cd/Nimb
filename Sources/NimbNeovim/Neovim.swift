// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import Synchronization

public final class Neovim: Sendable {
  public struct Termination: Sendable {
    public enum Reason: String, Sendable {
      case exit
      case uncaughtSignal
    }

    public var status: Int32
    public var reason: Reason
    public var standardError: String

    public init(
      status: Int32,
      reason: Reason,
      standardError: String,
    ) {
      self.status = status
      self.reason = reason
      self.standardError = standardError
    }
  }

  /// A value of the option of that name.
  public enum Background: String, Sendable {
    case dark
    case light
  }

  /// How the nimb command was run.
  public struct Invocation: Sendable {
    /// Set by a Neovim for what runs in its terminal, where nimb may have been run.
    private static let inheritedVariables: Set = ["NVIM", "NVIM_LISTEN_ADDRESS", "VIM", "VIMRUNTIME", "MYVIMRC", "_"]

    public var arguments: [String]
    public var environment: [String: String]

    public init(
      arguments: [String],
      environment: [String: String],
    ) {
      self.arguments = arguments
      self.environment = environment.filter { !Self.inheritedVariables.contains($0.key) }
    }
  }

  /// What to run and with which runtime.
  public struct Configuration: Sendable {
    /// The Neovim inside the app bundle, configured by the user's defaults.
    public static var bundled: Configuration {
      guard let executablePath = Bundle.main.path(forAuxiliaryExecutable: "nvim") else {
        preconditionFailure(
          "nvim is missing from the app bundle; run 'make neovim' and rebuild",
        )
      }
      let runtimeURL = Bundle.main.resourceURL!.appending(path: "nvim")
      return .init(
        executableURL: URL(filePath: executablePath),
        vimRuntimeURL: runtimeURL.appending(path: "runtime"),
        nimbModulesURL: runtimeURL.appending(path: "runtime/lua/nimb-gui"),
        nimbInitURL: runtimeURL.appending(path: "init.lua"),
        vimrc: UserDefaults.standard.vimrc,
        environmentOverlay: UserDefaults.standard.environmentOverlay,
        usesLoginShell: true,
      )
    }

    public var executableURL: URL
    public var vimRuntimeURL: URL
    /// The nimb-gui Lua modules and the init.lua that attaches them, sent on every attach.
    public var nimbModulesURL: URL
    public var nimbInitURL: URL
    public var vimrc: Vimrc
    public var environmentOverlay: [String: String]
    /// Starts Neovim with the login shell's environment, so PATH and the rest match the terminal.
    public var usesLoginShell: Bool
    /// Its environment stands in for the login shell's.
    public var invocation: Invocation? = nil
    /// The application's appearance, asked for on every attach, to be there before the config runs.
    public var background: (@MainActor @Sendable () -> Background)? = nil

    public init(
      executableURL: URL,
      vimRuntimeURL: URL,
      nimbModulesURL: URL,
      nimbInitURL: URL,
      vimrc: Vimrc,
      environmentOverlay: [String: String],
      usesLoginShell: Bool,
    ) {
      self.executableURL = executableURL
      self.vimRuntimeURL = vimRuntimeURL
      self.nimbModulesURL = nimbModulesURL
      self.nimbInitURL = nimbInitURL
      self.vimrc = vimrc
      self.environmentOverlay = environmentOverlay
      self.usesLoginShell = usesLoginShell
    }
  }

  private final class Launch: @unchecked Sendable {
    let process: Process
    let standardError: StandardErrorBuffer
    let shell: String?
    let shellEnvironment: [String: String]
    let nvimExecutablePath: String
    let nvimArguments: [String]

    init(
      process: Process,
      standardError: StandardErrorBuffer,
      shell: String?,
      shellEnvironment: [String: String],
      nvimExecutablePath: String,
      nvimArguments: [String],
    ) {
      self.process = process
      self.standardError = standardError
      self.shell = shell
      self.shellEnvironment = shellEnvironment
      self.nvimExecutablePath = nvimExecutablePath
      self.nvimArguments = nvimArguments
    }

    /// Starts Neovim with the login shell's environment, captured earlier,
    /// so no shell runs in between. Without one, the shell set up in makeLaunch stays.
    func startDirectly() async {
      guard
        let shell,
        let environment = await LoginShellEnvironment.resolve(shell: shell, base: shellEnvironment)
      else {
        return
      }
      process.executableURL = URL(filePath: nvimExecutablePath)
      process.arguments = nvimArguments
      process.environment = environment
    }
  }

  private final class StandardErrorBuffer: Sendable {
    private let data = Mutex(Data())

    var string: String {
      data.withLock { String(decoding: $0, as: UTF8.self) }
    }

    func append(_ newData: Data) {
      data.withLock { buffer in
        buffer.append(newData)
        if buffer.count > 65536 {
          buffer.removeFirst(buffer.count - 65536)
        }
      }
    }
  }

  /// Also written to disk where the server's runtime lacks nimb-gui, since
  /// :checkhealth only finds checks among files on 'runtimepath'.
  private static let installModulesLua = """
  local files = ...
  local has_runtime = #vim.api.nvim_get_runtime_file("lua/nimb-gui/init.lua", false) > 0
  local root = vim.fs.joinpath(vim.fn.stdpath("cache"), "nimb-gui")
  for file, source in pairs(files) do
    local module = file == "init.lua" and "nimb-gui" or "nimb-gui." .. file:gsub("%.lua$", "")
    package.loaded[module] = nil
    package.preload[module] = assert(loadstring(source, "=" .. module))
    if not has_runtime then
      local dir = vim.fs.joinpath(root, "lua", "nimb-gui")
      vim.fn.mkdir(dir, "p")
      local handle = io.open(vim.fs.joinpath(dir, file), "w")
      if handle then
        handle:write(source)
        handle:close()
      end
    end
  end
  if not has_runtime and not vim.tbl_contains(vim.opt.runtimepath:get(), root) then
    vim.opt.runtimepath:append(root)
  end
  """

  public static var initialOuterGridSize: IntegerSize {
    UserDefaults.standard.savedWindowGeometry?.outerGridSize
      ?? .init(columnsCount: 110, rowsCount: 34)
  }

  public let api: API

  private let isReattaching = Mutex(false)

  private let launch: Mutex<Launch>
  private let workingDirectory: URL?
  private let configuration: Configuration

  /// The number `NeovimNotification.channelClosed` reports the server in use by.
  public var channelNumber: Int {
    api.rpc.channelNumber
  }

  /// `workingDirectory` is where Neovim starts, now and after a restart; the
  /// home directory when nil.
  public init(workingDirectory: URL? = nil, configuration: Configuration = .bundled) {
    self.workingDirectory = workingDirectory
    self.configuration = configuration
    let launch = Self.makeLaunch(workingDirectory: workingDirectory, configuration: configuration)
    self.launch = .init(launch)
    api = .init(RPC(ProcessChannel(launch.process)))
  }

  private static func makeLaunch(workingDirectory: URL?, configuration: Configuration) -> Launch {
    let process = Process()

    process.qualityOfService = .userInteractive

    var environment = configuration.environmentOverlay
    // percentEncoded: false, because this is a filesystem path and not a URL
    // component, and a path with a space would otherwise arrive with %20.
    environment["VIMRUNTIME"] = configuration.vimRuntimeURL
      .absoluteURL
      .path(percentEncoded: false)
      .replacing(/\/$/, with: "")
    // Paths travel in the environment, so a space or quote cannot rewrite the
    // command. The login shell picks up PATH; exec avoids a parent process.
    let nvimExecutablePath = configuration.executableURL.path(percentEncoded: false)
    var shellEnvironment = environment
    environment["NIMB_NVIM_EXECUTABLE"] = nvimExecutablePath

    var vimrcArgument = ""
    var nvimArguments = ["--embed"]
    switch configuration.vimrc {
    case .default:
      break

    case .norc:
      vimrcArgument = " -u NORC"
      nvimArguments += ["-u", "NORC"]

    case .none:
      vimrcArgument = " -u NONE"
      nvimArguments += ["-u", "NONE"]

    case let .custom(url):
      // Same reason as above: the path is passed through, not spliced in.
      environment["NIMB_NVIM_VIMRC"] = url.path(percentEncoded: false)
      vimrcArgument = " -u \"$NIMB_NVIM_VIMRC\""
      nvimArguments += ["-u", url.path(percentEncoded: false)]
    }

    var shell: String?
    if let invocation = configuration.invocation {
      process.environment = configuration.environmentOverlay
        .merging(invocation.environment) { $1 }
        .merging(["VIMRUNTIME": environment["VIMRUNTIME"]!]) { $1 }
      process.executableURL = configuration.executableURL
      // Last, for its -u or --clean to count over the setting.
      process.arguments = nvimArguments + invocation.arguments
    } else if configuration.usesLoginShell {
      let loginShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
      shell = loginShell
      let base = LoginShellEnvironment.base(for: loginShell, from: ProcessInfo.processInfo.environment)
      shellEnvironment.merge(base) { current, _ in current }
      process.environment = environment.merging(base) { current, _ in current }
      process.executableURL = URL(filePath: loginShell)
      process.arguments = [
        "-l",
        "-c",
        "exec \"$NIMB_NVIM_EXECUTABLE\" --embed" + vimrcArgument,
      ]
    } else {
      process.environment = ProcessInfo.processInfo.environment.merging(shellEnvironment) { $1 }
      process.executableURL = configuration.executableURL
      process.arguments = nvimArguments
    }

    process.currentDirectoryURL = workingDirectory ?? FileManager.default
      .homeDirectoryForCurrentUser

    let standardError = StandardErrorBuffer()
    let standardErrorPipe = Pipe()
    process.standardError = standardErrorPipe

    standardErrorPipe.fileHandleForReading.readabilityHandler = { fileHandle in
      let data = fileHandle.availableData
      guard !data.isEmpty else {
        return
      }
      standardError.append(data)
    }

    return .init(
      process: process,
      standardError: standardError,
      shell: shell,
      shellEnvironment: shellEnvironment,
      nvimExecutablePath: nvimExecutablePath,
      nvimArguments: nvimArguments,
    )
  }

  /// The channel closes a moment before the process counts as exited.
  private static func hasExited(_ process: Process) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(1)
    while process.isRunning, ContinuousClock.now < deadline, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return !process.isRunning
  }

  public func bootstrap(outerGridSize: IntegerSize? = nil) async throws -> Termination {
    try await run(launch.withLock { $0 }, outerGridSize: outerGridSize)
  }

  public func restart(outerGridSize: IntegerSize? = nil) async throws -> Termination {
    let newLaunch = Self.makeLaunch(workingDirectory: workingDirectory, configuration: configuration)
    launch.withLock { $0 = newLaunch }
    api.rpc.reconnect(to: ProcessChannel(newLaunch.process))
    return try await run(newLaunch, outerGridSize: outerGridSize)
  }

  /// Returns the RPC channel number `NeovimNotification.channelClosed` reports
  /// once the server goes away. `onConnect` runs before the server is told anything.
  public func reattach(
    to address: String,
    channelConfig: [Value: Value] = [:],
    outerGridSize: IntegerSize? = nil,
    onConnect: @Sendable () async -> Void = { },
  ) async throws
    -> Int
  {
    do {
      let channel = try await SocketChannel.connect(to: address)
      await onConnect()
      let channelNumber = api.rpc.reconnect(to: channel)
      try await sendClientInfo()
      try await installRuntime()
      if !channelConfig.isEmpty {
        do {
          try await api.nvimChanSet(chan: 0, config: channelConfig)
        } catch let error as NeovimError {
          // Neovim before 0.13 has no channel properties, but attaches all the same.
          logger.info("Could not set the channel properties: \(dumped(error.raw))")
        }
      }
      try await attachUI(outerGridSize: outerGridSize)
      return channelNumber
    } catch {
      isReattaching.withLock { $0 = false }
      throw error
    }
  }

  public func prepareForReattach() {
    isReattaching.withLock { $0 = true }
  }

  public func consumeExpectedServerExit() -> Bool {
    isReattaching.withLock { value in
      defer { value = false }
      return value
    }
  }

  private func run(_ launch: Launch, outerGridSize: IntegerSize? = nil) async throws -> Termination {
    let process = launch.process
    let (terminations, continuation) = AsyncStream<Int32>.makeStream()
    process.terminationHandler = { process in
      continuation.yield(process.terminationStatus)
      continuation.finish()
    }
    await launch.startDirectly()
    try process.run()

    do {
      let version = Bundle.main.version ?? (0, 0, 0)
      try await api.nvimSetClientInfo(
        name: "Nimb",
        version: [
          "major": .integer(version.major),
          "minor": .integer(version.minor),
          "patch": .integer(version.patch),
          "prerelease": "dev",
        ],
        type: "ui",
        methods: ["nimb_notify": .dictionary([
          "async": true,
          "nargs": .integer(3),
        ])],
        attributes: [:],
      )

      try await installRuntime()
      try await attachUI(outerGridSize: outerGridSize)
    } catch {
      if await Self.hasExited(process) {
        // Neovim exiting during startup is what failed the call; report the exit.
        return await termination(of: launch, terminations: terminations)
      }
      process.terminate()
      _ = await terminations.first(where: { _ in true })
      process.terminationHandler = nil
      throw error
    }

    return await termination(of: launch, terminations: terminations)
  }

  private func termination(of launch: Launch, terminations: AsyncStream<Int32>) async -> Termination {
    let process = launch.process
    let status = await terminations.first(where: { _ in true }) ?? process.terminationStatus
    process.terminationHandler = nil
    let reason: Termination.Reason = process.terminationReason == .exit ? .exit : .uncaughtSignal
    let standardError = launch.standardError.string
    return .init(status: status, reason: reason, standardError: standardError)
  }

  /// Sent on every attach instead of relying on the server's runtime, which
  /// lacks nimb-gui when the server came from :connect.
  private func installRuntime() async throws {
    let moduleURL = configuration.nimbModulesURL
    var modules = [Value: Value]()
    for name in try FileManager.default.contentsOfDirectory(atPath: moduleURL.path(percentEncoded: false))
      where name.hasSuffix(".lua")
    {
      modules[.string(name)] = try .string(String(contentsOf: moduleURL.appending(path: name), encoding: .utf8))
    }
    try await api.nvimExecLua(code: Self.installModulesLua, args: [.dictionary(modules)])

    let initLua = try String(contentsOf: configuration.nimbInitURL, encoding: .utf8)
    let background = await configuration.background?()
    try await api.nvimExecLua(code: initLua, args: background.map { [.string($0.rawValue)] } ?? [])
  }

  private func sendClientInfo() async throws {
    let version = Bundle.main.version ?? (0, 0, 0)
    try await api.nvimSetClientInfo(
      name: "Nimb",
      version: [
        "major": .integer(version.major),
        "minor": .integer(version.minor),
        "patch": .integer(version.patch),
        "prerelease": "dev",
      ],
      type: "ui",
      methods: ["nimb_notify": .dictionary([
        "async": true,
        "nargs": .integer(3),
      ])],
      attributes: [:],
    )
  }

  private func attachUI(outerGridSize: IntegerSize? = nil) async throws {
    let uiOptions: UIOptions = [
      .extMultigrid,
      .extHlstate,
      .extTabline,
    ]
    let outerGridSize = outerGridSize ?? Self.initialOuterGridSize
    try await api.nvimUIAttach(
      width: outerGridSize.columnsCount,
      height: outerGridSize.rowsCount,
      options: uiOptions.nvimUIAttachOptions,
    )
  }
}
