// SPDX-License-Identifier: MIT

import QuartzCore

/// Answers that take a while to get. Hands out the last known one at once, and
/// asks again behind it when that is too old.
@MainActor
public final class AnswerCache<Key: Hashable & Sendable, Answer: Sendable> {
  private let lifetime: TimeInterval
  private let capacity: Int
  private let now: @MainActor () -> TimeInterval
  private let ask: @MainActor (Key) async -> Answer
  private let onAnswer: @MainActor () -> Void
  private var answers = [Key: (answer: Answer, receivedAt: TimeInterval)]()
  private var askedKeys = Set<Key>()

  public init(
    lifetime: TimeInterval,
    capacity: Int = 512,
    now: @escaping @MainActor () -> TimeInterval = { CACurrentMediaTime() },
    ask: @escaping @MainActor (Key) async -> Answer,
    onAnswer: @escaping @MainActor () -> Void,
  ) {
    self.lifetime = lifetime
    self.capacity = capacity
    self.now = now
    self.ask = ask
    self.onAnswer = onAnswer
  }

  /// nil until the first answer, which `onAnswer` tells of.
  public func answer(for key: Key) -> Answer? {
    let known = answers[key]
    let isStale = known.map { now() - $0.receivedAt > lifetime } ?? true
    if isStale, askedKeys.insert(key).inserted {
      Task {
        let answer = await ask(key)
        askedKeys.remove(key)
        if answers.count > capacity {
          answers.removeAll()
        }
        answers[key] = (answer, now())
        onAnswer()
      }
    }
    return known?.answer
  }
}
