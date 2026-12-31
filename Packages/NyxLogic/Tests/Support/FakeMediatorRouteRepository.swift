import NyxDomain
import os

/// An in-memory `MediatorRouteRepository`: the level follows what `setPrivacyLevel` stores unless
/// the test makes it refuse. The calls are recorded.
public final class FakeMediatorRouteRepository: MediatorRouteRepository {
  private let choice: StateCell<PrivacyLevel>
  private let state = OSAllocatedUnfairLock(
    initialState: (
      calls: [PrivacyLevel](), leavings: [PrivacyLevel?](), lowerFails: false,
      raiseUnstored: false, raiseFails: false
    ))

  public let isAvailable: Bool
  private let chosen: OSAllocatedUnfairLock<(chosen: Bool, storeFails: Bool)>

  /// `chosen: false` is an account that has picked no level, which reads as `.maximum`.
  public init(level: PrivacyLevel = .standard, isAvailable: Bool = true, chosen: Bool = true) {
    choice = StateCell(chosen ? level : .maximum)
    self.isAvailable = isAvailable
    self.chosen = OSAllocatedUnfairLock(initialState: (chosen, false))
  }

  public var isLevelChosen: Bool { chosen.withLock { $0.chosen } }

  private let unread = OSAllocatedUnfairLock(initialState: false)

  /// A stored level that cannot be read yet.
  public func levelUnread() { unread.withLock { $0 = true } }

  public var isLevelKnown: Bool { !unread.withLock { $0 } }

  private let unwritten = OSAllocatedUnfairLock(initialState: false)

  public func storeRaise() -> Bool {
    let stillRefused = state.withLock { $0.raiseUnstored }
    return unwritten.withLock {
      if !stillRefused { $0 = false }
      return !$0
    }
  }

  /// Makes the first choice refuse, as an unwritten Keychain entry does.
  public func firstChoiceFails(_ fails: Bool) { chosen.withLock { $0.storeFails = fails } }

  public func chooseInitialLevel(_ level: PrivacyLevel) -> Bool {
    guard !chosen.withLock({ $0.storeFails }) else { return false }
    chosen.withLock { $0.chosen = true }
    choice.value = level
    return true
  }

  /// What `setPrivacyLevel` was asked, oldest first.
  public var calls: [PrivacyLevel] { state.withLock { $0.calls } }

  /// The level each call of `setPrivacyLevel` said was left through the offer, oldest first.
  public var leavings: [PrivacyLevel?] { state.withLock { $0.leavings } }

  /// Makes a lowering refuse, as an unwritten one does in the real store.
  public func lowerFails(_ fails: Bool) { state.withLock { $0.lowerFails = fails } }

  /// Makes a raise refuse and change nothing, as a build that cannot go to Tor does.
  public func raiseFails(_ fails: Bool) { state.withLock { $0.raiseFails = fails } }

  /// Makes a raise take effect but answer that it was not stored.
  public func raiseUnstored(_ unstored: Bool) { state.withLock { $0.raiseUnstored = unstored } }

  private let held = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  /// Every change from now on waits for `hold` once the level has moved, as one does whose rest
  /// still runs.
  public func holdAfterLevelMoves(_ hold: @escaping @Sendable () async -> Void) {
    held.withLock { $0 = hold }
  }

  private let heldBefore = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  /// Every change from now on waits for `hold` before the level moves.
  public func holdBeforeLevelMoves(_ hold: @escaping @Sendable () async -> Void) {
    heldBefore.withLock { $0 = hold }
  }

  private let left = OSAllocatedUnfairLock(
    initialState: (level: PrivacyLevel?.none, reads: 0))

  /// The level stored as left through the offer of Standard, whatever the level is now.
  public var storedReturnLevel: PrivacyLevel? { left.withLock { $0.level } }

  /// How often the stored level was asked for.
  public var returnReads: Int { left.withLock { $0.reads } }

  public func returnLevel() -> PrivacyLevel? {
    let stored = left.withLock { state in
      state.reads += 1
      return state.level
    }
    return choice.value == .standard ? stored : nil
  }

  public func rememberReturnLevel(_ level: PrivacyLevel) { left.withLock { $0.level = level } }

  private let raises = OSAllocatedUnfairLock(initialState: [Bool]())

  /// What `setRaisePending` was told, oldest first.
  public var raisePendingCalls: [Bool] { raises.withLock { $0 } }

  public func setRaisePending(_ pending: Bool) { raises.withLock { $0.append(pending) } }

  public var privacyLevel: PrivacyLevel { choice.value }

  public var isTorForAll: Bool { choice.value.torForAll }

  public func observePrivacyLevel() -> AsyncStream<PrivacyLevel> { choice.observe() }

  public func torForAll() -> AsyncStream<Bool> {
    let levels = choice.observe()
    return AsyncStream { continuation in
      let task = Task {
        for await level in levels { continuation.yield(level.torForAll) }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func setPrivacyLevel(_ level: PrivacyLevel, leaving: PrivacyLevel?) async -> Bool {
    let (lowerFails, raiseUnstored, raiseFails) = state.withLock { state in
      state.calls.append(level)
      state.leavings.append(leaving)
      return (state.lowerFails, state.raiseUnstored, state.raiseFails)
    }
    let raising = level > choice.value
    if !raising, lowerFails { return false }
    if raising, raiseFails { return false }
    await heldBefore.withLock { $0 }?()
    // As the real store, in one step before the level is seen to move: the way back that is left,
    // or none for a level that moves any other way
    if leaving != nil || level != choice.value { left.withLock { $0.level = leaving } }
    if raising { unwritten.withLock { $0 = raiseUnstored } }
    choice.value = level
    await held.withLock { $0 }?()
    return !(raising && raiseUnstored)
  }
}
