// SPDX-License-Identifier: MIT

import SwiftUI

struct AboutView: View {
  private static let repositoryURL = URL(string: "https://github.com/foxacid7cd/Nimb")!

  @Environment(\.accessibilityReduceMotion) private var reducesMotion
  @State private var start = Date.now
  @State private var isFinished = false

  var neovimVersion: String? = nil

  private var version: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? ""
    let build = info?["CFBundleVersion"] as? String ?? ""
    #if DEBUG
      return "Version \(version) (\(build)), Debug"
    #else
      return "Version \(version) (\(build))"
    #endif
  }

  private var copyright: String {
    Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
  }

  var body: some View {
    VStack(spacing: 14) {
      TimelineView(.animation(paused: reducesMotion || isFinished)) { timeline in
        LogoView(time: reducesMotion || isFinished ? LogoView.duration : timeline.date.timeIntervalSince(start))
      }
      .frame(width: 264)
      VStack(spacing: 3) {
        Text(version)
        if let neovimVersion {
          Text("Neovim \(neovimVersion)")
            .foregroundStyle(.secondary)
        }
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
    .padding(.top, 44)
    .padding(.bottom, 24)
    .frame(width: 360)
    .onAppear { start = .now }
    .task {
      try? await Task.sleep(for: .seconds(LogoView.duration))
      isFinished = true
    }
  }
}
