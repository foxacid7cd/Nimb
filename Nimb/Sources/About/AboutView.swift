// SPDX-License-Identifier: MIT

import SwiftUI

struct AboutView: View {
  @Environment(\.accessibilityReduceMotion) private var reducesMotion
  @State private var start = Date.now
  @State private var isFinished = false
  @State private var neovimVersion: String? = nil

  var body: some View {
    TimelineView(.animation(paused: reducesMotion || isFinished)) { timeline in
      AboutContentView(
        time: reducesMotion || isFinished ? LogoView.duration : timeline.date.timeIntervalSince(start),
        neovimVersion: neovimVersion,
      )
    }
    .onAppear { start = .now }
    .task {
      neovimVersion = await BundledNeovim.version()
    }
    .task {
      try? await Task.sleep(for: .seconds(LogoView.duration))
      isFinished = true
    }
  }
}

struct AboutContentView: View {
  private static let repositoryURL = URL(string: "https://github.com/foxacid7cd/Nimb")!

  var time: TimeInterval
  var neovimVersion: String? = nil

  private var version: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? ""
    let build = info?["CFBundleVersion"] as? String ?? ""
    return "Version \(version) (\(build))"
  }

  private var copyright: String {
    Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
  }

  var body: some View {
    let reveal = LogoView.progress(at: time, from: 1.5, to: 2)
    VStack(spacing: 0) {
      LogoView(time: time)
        .frame(width: 264)
      VStack(spacing: 14) {
        VStack(spacing: 3) {
          Text(version)
          Text(neovimVersion.map { "Neovim \($0)" } ?? " ")
            .foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
        HStack(spacing: 18) {
          Link("GitHub", destination: Self.repositoryURL)
          Link("Release Notes", destination: Self.repositoryURL.appending(path: "releases"))
        }
        Text(copyright)
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      .padding(.top, 12)
      .opacity(reveal)
      .offset(y: 6 * (1 - reveal))
    }
    .padding(.top, 44)
    .padding(.bottom, 24)
    .frame(width: 360)
  }
}
