import NyxData
import os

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
