// SPDX-License-Identifier: MIT

@testable import NimbState
import NimbCore
import Testing

struct CellTests {
  @Test func `a line starts with the default highlight`() {
    let cells = cells([.init(text: "a"), .init(text: "b", highlightID: 4, repeatCount: 2), .init(text: "c")])

    #expect(cells.map(\.character) == ["a", "b", "b", "c"])
    #expect(cells.map(\.highlightID) == [0, 4, 4, 4])
  }

  @Test func `an empty cell makes only the one before it double-width`() {
    let cells = cells([.init(text: "a"), .init(text: "字"), .init(text: ""), .init(text: "b")])

    #expect(cells.map(\.isDoubleWidth) == [false, true, false, false])
    #expect(cells.map(\.character) == ["a", "字", nil, "b"])
  }

  @Test func `an empty cell can come first`() {
    let cells = cells([.init(text: ""), .init(text: "a")])

    #expect(cells.map(\.character) == [nil, "a"])
    #expect(cells.allSatisfy { !$0.isDoubleWidth })
  }

  @Test func `of a text of many characters the first is kept, and it is an error`() {
    var errorsCount = 0
    let cells = [Cell](.init(runs: [.init(text: "ab"), .init(text: "c")])) { _ in errorsCount += 1 }

    #expect(cells.map(\.character) == ["a", "c"])
    #expect(errorsCount == 1)
  }

  private func cells(_ runs: [RawCellRun]) -> [Cell] {
    [Cell](.init(runs: runs)) { Issue.record($0) }
  }
}
