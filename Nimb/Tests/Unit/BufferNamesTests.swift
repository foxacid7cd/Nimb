// SPDX-License-Identifier: MIT

import Foundation
import NimbNeovim
import NimbState
import Testing

struct BufferNamesTests {
  private static func buffer(_ number: UInt8, _ name: String) -> Buffer {
    .init(id: .init(data: Data([number])), name: name)
  }

  @Test func `a file buffer shows its name and folder`() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    let buffer = Self.buffer(1, (home as NSString).appendingPathComponent("src/app/main.swift"))
    #expect(buffer.displayName == "main.swift")
    #expect(buffer.directory == "~/src/app")
  }

  @Test func `unnamed and terminal buffers have no folder`() {
    #expect(Self.buffer(1, "").displayName == "Untitled")
    #expect(Self.buffer(1, "").directory == nil)
    let terminal = Self.buffer(2, "term://~/src//4242:/bin/zsh")
    #expect(terminal.displayName == "Terminal: /bin/zsh")
    #expect(terminal.directory == nil)
  }

  @Test func `tabs show the folder only where different files share a name`() {
    let names = ["~/a/init.lua", "~/b/init.lua", "init.lua", "~/a/main.swift", "~/a/main.swift", ""]
    let tabpages = names.enumerated().map { Tabpage(id: .init(data: Data([UInt8($0)])), name: $1) }
    #expect(tabpages.labels == ["init.lua — a", "init.lua — b", "init.lua", "main.swift", "main.swift", "Untitled"])
  }

  @Test func `filtering keeps the order and puts names with the query first`() {
    let buffers = [
      Self.buffer(1, "/src/view/Tabline.swift"),
      Self.buffer(2, "/src/tab/Grid.swift"),
      Self.buffer(3, "/src/TablineView.swift"),
      Self.buffer(4, "/src/README.md"),
    ]
    #expect(buffers.filtered(by: "").map(\.name) == buffers.map(\.name))
    #expect(buffers.filtered(by: "TAB").map(\.id) == [buffers[0].id, buffers[2].id, buffers[1].id])
    #expect(buffers.filtered(by: "tlv").map(\.id) == [buffers[2].id])
    #expect(buffers.filtered(by: "xyz").isEmpty)
  }
}
