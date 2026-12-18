// SPDX-License-Identifier: MIT

import ProjectDescription

/// Shared pieces of the Nimb project graph, reproducing the hand-maintained
/// Nimb.xcodeproj it replaced.
public enum Nimb {
  public static let destinations: Destinations = .macOS
  public static let deploymentTargets: DeploymentTargets = .macOS("15.6")

  /// The Neovim API bindings, produced by `make generate` and git-ignored.
  /// Declared as generated so a clean checkout still references them.
  public static let generatedSources: [SourceFileGlob] = [
    .generated("Sources/NimbNeovim/Generated/APIError.swift"),
    .generated("Sources/NimbNeovim/Generated/APIFunctions.swift"),
    .generated("Sources/NimbNeovim/Generated/References.swift"),
    .generated("Sources/NimbNeovim/Generated/UIEvent.swift"),
    .generated("Sources/NimbNeovim/Generated/UIOption.swift"),
  ]

  private static let base: SettingsDictionary = [
    "SWIFT_VERSION": "6.0",
    "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
    "SWIFT_UPCOMING_FEATURE_GLOBAL_CONCURRENCY": "YES",
    "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
    "DEAD_CODE_STRIPPING": "YES",
    "CODE_SIGN_STYLE": "Automatic",
    "DEVELOPMENT_TEAM": "",
    "CLANG_ENABLE_MODULES": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "CLANG_CXX_LANGUAGE_STANDARD": "gnu++20",
    "ENABLE_HARDENED_RUNTIME": "NO",
    "MTL_FAST_MATH": "YES",
  ]

  public static func settings(
    base extra: SettingsDictionary = [:],
    debug: SettingsDictionary = [:],
    release: SettingsDictionary = [:],
  )
    -> Settings
  {
    .settings(
      base: base.merging(extra) { $1 },
      configurations: [
        .debug(name: "Debug", settings: [
          "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
          "GCC_PREPROCESSOR_DEFINITIONS": "DEBUG=1 $(inherited)",
          // NIMB_SWIFT_OPTIMIZATION_LEVEL=-O on the xcodebuild line profiles a Debug
          // build at release speed; a plain override would reach the packages too.
          "SWIFT_OPTIMIZATION_LEVEL": "$(NIMB_SWIFT_OPTIMIZATION_LEVEL:default=-Onone)",
          "GCC_OPTIMIZATION_LEVEL": "0",
          "ONLY_ACTIVE_ARCH": "YES",
          "DEBUG_INFORMATION_FORMAT": "dwarf",
          "ENABLE_TESTABILITY": "YES",
          "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
        ].merging(debug) { $1 }),
        .release(name: "Release", settings: [
          "SWIFT_OPTIMIZATION_LEVEL": "-O",
          "SWIFT_COMPILATION_MODE": "wholemodule",
          "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
          "ENABLE_NS_ASSERTIONS": "NO",
          "MTL_ENABLE_DEBUG_INFO": "NO",
        ].merging(release) { $1 }),
      ],
      defaultSettings: .recommended,
    )
  }
}
