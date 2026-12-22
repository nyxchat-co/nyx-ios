import Foundation
import NyxDomain
import os

@testable import NyxWake

/// A `WakeNotifier` that records what it was asked to post.
final class RecordingWakeNotifier: WakeNotifier, @unchecked Sendable {
  private let posted = OSAllocatedUnfairLock(initialState: [Set<NotificationKind>]())

  var calls: [Set<NotificationKind>] { posted.withLock { $0 } }

  func notifyWake(_ kinds: Set<NotificationKind>) { posted.withLock { $0.append(kinds) } }

  func canShowMessageWakes() async -> Bool { true }
}

/// A folder of its own for one test's store, removed with it.
final class StoreFolder: Sendable {
  let url: URL

  init() {
    url = FileManager.default.temporaryDirectory
      .appending(path: "WakeTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  deinit { try? FileManager.default.removeItem(at: url) }

  /// A store whose clock stands at the middle of day 20 000, where the tests' pages are.
  func store(now: Int64 = 20_000 * 86_400_000 + 61_000) -> WakeTagStore {
    WakeTagStore(directory: url, now: { now })
  }
}

let wakeKeyBytes = Data((0..<32).map(UInt8.init))
let otherKeyBytes = Data((1...32).map(UInt8.init))
let wakeSlotId = WakeTags.slotId(of: wakeKeyBytes)
let otherSlotId = WakeTags.slotId(of: otherKeyBytes)
