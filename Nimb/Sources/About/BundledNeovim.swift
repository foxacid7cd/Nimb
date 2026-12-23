// SPDX-License-Identifier: MIT

import Foundation

enum BundledNeovim {
  @concurrent
  static func version() async -> String? {
    guard let path = Bundle.main.path(forAuxiliaryExecutable: "nvim") else {
      return nil
    }
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = ["--version"]
    process.standardOutput = output
    guard
      (try? process.run()) != nil,
      let data = try? output.fileHandleForReading.readToEnd(),
      let firstLine = String(decoding: data, as: UTF8.self).split(separator: "\n").first
    else {
      return nil
    }
    return firstLine.split(separator: " ").last.map { String($0.trimmingPrefix("v")) }
  }
}
