import NyxDomain
import NyxFoundation
import NyxPersistence
import os

@testable import NyxData

extension MailboxMoveTimes {
  /// Times kept in memory, `kept` at first.
  static func inMemory(_ kept: [String: Int64] = [:]) -> MailboxMoveTimes {
    let times = OSAllocatedUnfairLock(initialState: kept)
    return MailboxMoveTimes(
      due: { key in times.withLock { $0[key] ?? 0 } },
      keep: { key, at in times.withLock { $0[key] = at } })
  }

  /// Times of which a move and a move back have come already.
  static func passed() -> MailboxMoveTimes {
    inMemory(["rebind_next_move_at": 1, "rebind_next_move_back_at": 1])
  }
}

extension LinkPairQuiet {
  /// A phone with no link pair on a mailbox, which holds nothing back.
  static func none() -> LinkPairQuiet {
    LinkPairQuiet(
      pairs: { [] }, lastUp: { _ in 0 }, hitPending: { _ in false }, times: .inMemory(),
      anonymity: FixedAnonymity(isOn: true))
  }
}

extension FirstWriteWait {
  /// A phone on which no mailbox waits for its first write.
  static func none(_ storage: TestDatabase) -> FirstWriteWait {
    FirstWriteWait(
      store: storage.deviceStore, isolated: NoIsolatedMailboxes(), clock: SystemClock())
  }
}
