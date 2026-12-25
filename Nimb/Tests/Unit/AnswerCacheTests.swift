// SPDX-License-Identifier: MIT

import NimbCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AnswerCacheTests {
  private var now = 0.0
  private var asked = [String]()
  private let (arrivals, arrival) = AsyncStream.makeStream(of: Void.self)

  /// Answers with the key and how many times anything was asked.
  private lazy var cache = AnswerCache<String, String>(lifetime: 2, capacity: 2, now: { [unowned self] in now }) { [unowned self] key in
    asked.append(key)
    return key + String(asked.count)
  } onAnswer: { [arrival] in
    arrival.yield()
  }

  @Test func `an answer is asked for once, and kept`() async {
    #expect(cache.answer(for: "a") == nil)
    #expect(cache.answer(for: "a") == nil)
    await answerArrives()

    now = 2
    #expect(cache.answer(for: "a") == "a1")
    #expect(cache.answer(for: "b") == nil)
    await answerArrives()
    #expect(asked == ["a", "b"])
  }

  @Test func `an old answer is handed out while a new one is on its way`() async {
    _ = cache.answer(for: "a")
    await answerArrives()

    now = 2.1
    #expect(cache.answer(for: "a") == "a1")
    #expect(cache.answer(for: "a") == "a1")
    await answerArrives()
    #expect(cache.answer(for: "a") == "a2")
    #expect(asked == ["a", "a"])
  }

  @Test func `answers do not pile up`() async {
    for key in ["a", "b", "c", "d"] {
      _ = cache.answer(for: key)
      await answerArrives()
    }
    #expect(cache.answer(for: "d") == "d4")
    #expect(cache.answer(for: "a") == nil)
    await answerArrives()
  }

  private func answerArrives() async {
    var iterator = arrivals.makeAsyncIterator()
    await iterator.next()
  }
}
