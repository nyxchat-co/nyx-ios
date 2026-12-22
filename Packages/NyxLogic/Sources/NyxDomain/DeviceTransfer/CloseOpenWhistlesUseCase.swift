import NyxFoundation
import os

/// Closes every open or pending whistle, hidden ones included, before the old phone is erased:
/// whistle threads never move to the new phone, so the organisation is told the source left. Best
/// effort and bounded: a close that fails is skipped, and the whole pass stops after `budget`. The port of nyx-android's
/// `CloseOpenWhistlesUseCase`.
public struct CloseOpenWhistlesUseCase: Sendable {
  /// How long the pass may take, as Android's `BUDGET_MILLIS`. A close goes over Tor and its link
  /// may need up to `AppConstants.Whistle.closeWaitForLink` to come up, so the pass is longer than
  /// a clearnet one.
  public static let budget: Duration = .milliseconds(90_000)

  private let getConversations: GetConversationsIncludingHiddenUseCase
  private let closeWhistle: CloseWhistleUseCase
  private let clock: any Clock<Duration>
  private let log: NyxLog

  public init(
    getConversations: GetConversationsIncludingHiddenUseCase, closeWhistle: CloseWhistleUseCase
  ) {
    self.init(
      getConversations: getConversations, closeWhistle: closeWhistle, clock: ContinuousClock(),
      log: NyxLog(.backup))
  }

  init(
    getConversations: GetConversationsIncludingHiddenUseCase, closeWhistle: CloseWhistleUseCase,
    clock: any Clock<Duration>, log: NyxLog
  ) {
    self.getConversations = getConversations
    self.closeWhistle = closeWhistle
    self.clock = clock
    self.log = log
  }

  /// The number of whistles closed.
  ///
  /// The pass and the budget race. The pass that outlasts the budget is cancelled and left to end
  /// on its own: a close the repository does not cancel is not waited for.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled.
  @discardableResult
  public func callAsFunction(budget: Duration = Self.budget) async throws -> Int {
    let counter = CloseCounter()
    let (finished, signal) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let pass = Task { [self] in
      try? await closeAll(counter)
      signal.yield()
    }
    let timer = Task { [clock] in
      try? await clock.sleep(for: budget)
      signal.yield()
    }
    await withTaskCancellationHandler {
      for await _ in finished { break }
    } onCancel: {
      pass.cancel()
      timer.cancel()
      signal.finish()
    }
    pass.cancel()
    timer.cancel()
    try Task.checkCancellation()
    return counter.value
  }

  private func closeAll(_ counter: CloseCounter) async throws {
    let open: [Conversation]
    do {
      var first: [Conversation] = []
      for try await conversations in getConversations() {
        first = conversations
        break
      }
      open = first.filter { $0.type == .whistle && $0.status != .closed }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("Whistles not listed: \(errorTypeName(error))")
      return
    }
    for whistle in open {
      try Task.checkCancellation()
      if case .success = await closeWhistle(conversationId: whistle.id, reason: .sourceLeft) {
        counter.increment()
      }
    }
  }
}

/// The closes that went through, counted by the pass and read after it ended.
private final class CloseCounter: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var value: Int { count.withLock { $0 } }

  func increment() { count.withLock { $0 += 1 } }
}
