// SPDX-License-Identifier: MIT

import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
  name: "Nimb",
  organizationName: "foxacid7cd",
  options: .options(
    automaticSchemesOptions: .enabled(),
    disableBundleAccessors: true,
    // Xcode's own generated asset symbols are used instead, and Tuist's
    // accessors reference the Bundle.module that disableBundleAccessors removes.
    disableSynthesizedResourceAccessors: true,
  ),
  packages: [
    // Xcode's native SPM integration: Tuist's does not pass -package-name, so
    // packages using the `package` access level fail to build.
    .remote(url: "https://github.com/apple/swift-collections.git", requirement: .upToNextMajor(from: "1.7.8")),
    .remote(url: "https://github.com/apple/swift-argument-parser.git", requirement: .upToNextMajor(from: "1.8.2")),
    .remote(url: "https://github.com/swiftlang/swift-syntax.git", requirement: .upToNextMajor(from: "604.0.0")),
  ],
  settings: .settings(
    base: ["SDKROOT": "macosx"],
    defaultSettings: .recommended,
  ),
  targets: [
    // ── Macro plugin ────────────────────────────────────────────────────
    .target(
      name: "NimbMacros",
      destinations: Nimb.destinations,
      product: .macro,
      bundleId: "foxacid7cd.NimbMacros",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Sources/NimbMacros/**"],
      dependencies: [
        .package(product: "SwiftSyntaxMacros"),
        .package(product: "SwiftCompilerPlugin"),
      ],
      settings: Nimb.settings(base: ["SKIP_INSTALL": "YES"]),
    ),

    // ── Shared utilities ────────────────────────────────────────────────
    .target(
      name: "NimbCore",
      destinations: Nimb.destinations,
      product: .staticFramework,
      bundleId: "foxacid7cd.NimbCore",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Sources/NimbCore/**"],
      dependencies: [
        .macro(name: "NimbMacros"),
      ],
      settings: Nimb.settings(base: ["ENABLE_MODULE_VERIFIER": "YES"]),
    ),

    // ── Neovim RPC API and generated bindings ───────────────────────────
    .target(
      name: "NimbNeovim",
      destinations: Nimb.destinations,
      product: .staticFramework,
      bundleId: "foxacid7cd.NimbNeovim",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: .sourceFilesList(
        globs: [.glob("Sources/NimbNeovim/*.swift")] + Nimb.generatedSources,
      ),
      scripts: [
        .pre(
          path: "Scripts/require-generated-sources.sh",
          name: "Require generated Neovim bindings",
          basedOnDependencyAnalysis: false,
          shellPath: "/bin/zsh",
        ),
      ],
      dependencies: [
        .target(name: "NimbCore"),
      ],
      settings: Nimb.settings(base: ["ENABLE_MODULE_VERIFIER": "YES"]),
    ),

    // ── Application state and reducers ──────────────────────────────────
    .target(
      name: "NimbState",
      destinations: Nimb.destinations,
      product: .staticFramework,
      bundleId: "foxacid7cd.NimbState",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Sources/NimbState/**"],
      dependencies: [
        .target(name: "NimbNeovim"),
        .package(product: "DequeModule"),
        .package(product: "HashTreeCollections"),
        .package(product: "OrderedCollections"),
      ],
      settings: Nimb.settings(base: ["ENABLE_MODULE_VERIFIER": "YES"]),
    ),

    // ── Metal rendering ─────────────────────────────────────────────────
    .target(
      name: "NimbRendering",
      destinations: Nimb.destinations,
      product: .staticFramework,
      bundleId: "foxacid7cd.NimbRendering",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Sources/NimbRendering/**"],
      dependencies: [
        .target(name: "NimbState"),
        .target(name: "NimbCore"),
      ],
      settings: Nimb.settings(),
    ),

    // ── The app ─────────────────────────────────────────────────────────
    .target(
      name: "Nimb",
      destinations: Nimb.destinations,
      product: .app,
      productName: "Nimb",
      bundleId: "foxacid7cd.Nimb$(NIMB_BUNDLE_ID_SUFFIX)",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .dictionary([
        "CFBundleDevelopmentRegion": "$(DEVELOPMENT_LANGUAGE)",
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "$(PRODUCT_NAME)",
        "CFBundleDisplayName": "Nimb",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "LSMinimumSystemVersion": "$(MACOSX_DEPLOYMENT_TARGET)",
        "LSApplicationCategoryType": "public.app-category.developer-tools",
        "NSPrincipalClass": "NSApplication",
        "CFBundleDocumentTypes": .array([
          .dictionary([
            "CFBundleTypeName": "Text Document",
            "CFBundleTypeRole": "Editor",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": .array([
              "public.text",
              "public.plain-text",
              "public.source-code",
              "public.script",
              "public.shell-script",
              "public.xml",
              "public.json",
              "public.yaml",
              "net.daringfireball.markdown",
            ]),
          ]),
          // Any other file, the way a plain-text editor takes anything it is
          // handed, and directories, which Neovim opens with its file browser.
          .dictionary([
            "CFBundleTypeName": "Any File",
            "CFBundleTypeRole": "Editor",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": .array([
              "public.data",
              "public.folder",
            ]),
          ]),
        ]),
        // What the nimb command opens paths through: unlike a file URL, one
        // naming a file that does not exist yet, and a line and column.
        "CFBundleURLTypes": .array([
          .dictionary([
            "CFBundleURLName": "$(PRODUCT_BUNDLE_IDENTIFIER)",
            "CFBundleURLSchemes": .array(["nimb"]),
          ]),
        ]),
        "NSHumanReadableCopyright": "Copyright © 2022 foxacid7cd. All rights reserved.",
      ]),
      sources: ["Nimb/Sources/**"],
      resources: ["Nimb/Assets.xcassets"],
      scripts: [
        .post(
          path: "Scripts/copy-neovim-runtime.sh",
          name: "Copy Neovim Runtime",
          basedOnDependencyAnalysis: false,
          shellPath: "/bin/zsh",
        ),
        .post(
          path: "Scripts/copy-nimb-command.sh",
          name: "Copy nimb Command",
          basedOnDependencyAnalysis: false,
          shellPath: "/bin/zsh",
        ),
        .post(
          path: "Scripts/reseal-app-signature.sh",
          name: "Reseal App Signature",
          basedOnDependencyAnalysis: false,
          shellPath: "/bin/zsh",
        ),
      ],
      dependencies: [
        .target(name: "NimbRendering"),
        .target(name: "NimbState"),
        .target(name: "NimbNeovim"),
        .target(name: "NimbCore"),
        // libswiftObjectiveC.tbd. `.swiftLibrary` already prefixes "swift",
        // so the name here must not repeat it.
        .sdk(name: "ObjectiveC", type: .swiftLibrary, status: .required),
      ],
      settings: Nimb.settings(
        base: [
          "MARKETING_VERSION": "0.1.1",
          "CURRENT_PROJECT_VERSION": "1",
          "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
          "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "NO",
          "ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS": "YES",
          // Ad-hoc unless a local signing identity is passed in. Ad-hoc
          // rebuilds change the app's identity, so macOS re-asks for every
          // TCC permission; a stable certificate keeps the grants.
          "CODE_SIGN_IDENTITY[sdk=macosx*]": "$(NIMB_CODE_SIGN_IDENTITY:default=-)",
          // Manual, because automatic signing insists on a development team
          // the moment the identity is anything but ad-hoc.
          "CODE_SIGN_STYLE": "Manual",
          "PROVISIONING_PROFILE_SPECIFIER": "",
          "SWIFT_EMIT_LOC_STRINGS": "YES",
          "SWIFT_ENABLE_EMIT_CONST_VALUES": "YES",
          "SWIFT_ENFORCE_EXCLUSIVE_ACCESS": "debug-only",
          "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks",
          // The app links libswiftObjectiveC.tbd out of the SDK's swift dir.
          "LIBRARY_SEARCH_PATHS": "$(inherited) $(SDKROOT)/usr/lib/swift",
          // Metal shaders are inline MSL strings compiled at runtime, so the
          // app needs no Metal build phase.
          "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
          // View code only: the reducer and RPC layer live in modules that stay
          // nonisolated, and this setting is per-module.
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ],
        debug: [
          "NIMB_BUNDLE_ID_SUFFIX": "Debug",
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon-Debug",
        ],
        release: [
          "NIMB_BUNDLE_ID_SUFFIX": "",
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon-Release",
        ],
      ),
    ),

    .target(
      name: "NimbTests",
      destinations: Nimb.destinations,
      product: .unitTests,
      bundleId: "foxacid7cd.NimbTests",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Nimb/Tests/Unit/**"],
      dependencies: [
        .target(name: "NimbState"),
        .target(name: "NimbNeovim"),
        .target(name: "NimbCore"),
        .target(name: "NimbGenerator"),
        .target(name: "NimbRendering"),
      ],
      settings: Nimb.settings(),
    ),

    .target(
      name: "NimbPerformanceTests",
      destinations: Nimb.destinations,
      product: .unitTests,
      bundleId: "foxacid7cd.NimbPerformanceTests",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["Nimb/Tests/Performance/**"],
      dependencies: [
        .target(name: "NimbState"),
        .target(name: "NimbNeovim"),
        .target(name: "NimbCore"),
      ],
      settings: Nimb.settings(),
    ),

    // ── Neovim API code generator ───────────────────────────────────────
    .target(
      name: "NimbGenerator",
      destinations: Nimb.destinations,
      product: .staticFramework,
      bundleId: "foxacid7cd.NimbGenerator",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["generate/Generator/**"],
      dependencies: [
        .target(name: "NimbCore"),
        .package(product: "SwiftSyntax"),
        .package(product: "SwiftSyntaxBuilder"),
      ],
      settings: Nimb.settings(),
    ),
    .target(
      name: "generate",
      destinations: Nimb.destinations,
      product: .commandLineTool,
      bundleId: "foxacid7cd.generate",
      deploymentTargets: Nimb.deploymentTargets,
      infoPlist: .default,
      sources: ["generate/Generate.swift"],
      dependencies: [
        .target(name: "NimbGenerator"),
        .target(name: "NimbCore"),
        .package(product: "ArgumentParser"),
      ],
      settings: Nimb.settings(base: ["SKIP_INSTALL": "YES"]),
    ),

  ],
  schemes: [
    .scheme(
      name: "Nimb",
      shared: true,
      buildAction: .buildAction(targets: ["Nimb"]),
      testAction: .targets(["NimbTests"], configuration: "Debug"),
      runAction: .runAction(configuration: "Debug", executable: "Nimb"),
      archiveAction: .archiveAction(configuration: "Release"),
    ),
    .scheme(
      name: "NimbPerformanceTests",
      shared: true,
      buildAction: .buildAction(targets: ["NimbPerformanceTests"]),
      testAction: .targets(["NimbPerformanceTests"], configuration: "Debug"),
    ),
    .scheme(
      name: "generate",
      shared: true,
      buildAction: .buildAction(targets: ["generate"]),
      runAction: .runAction(configuration: "Debug", executable: "generate"),
    ),
  ],
)
