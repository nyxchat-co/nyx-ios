import Foundation
import NyxData
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// A closing that is its DID's name, for tests that need no key. A DID in `unsigned` gets none.
struct FakeCloser: Closer {
  private static let prefix = "closing:"

  var unsigned: Set<String> = []

  static func closing(_ did: String) -> Data { Data((prefix + did).utf8) }

  func sign(_ did: String) async throws -> Data? {
    unsigned.contains(did) ? nil : Self.closing(did)
  }

  func owner(of closing: Data) async throws -> String? {
    let text = String(decoding: closing, as: UTF8.self)
    guard text.hasPrefix(Self.prefix) else { return nil }
    return String(text.dropFirst(Self.prefix.count))
  }
}

/// The mediator's `did-close`, which notes what each frame held and on which link, and answers as
/// it is told: `ok` for each closing when told nothing.
final class FakeDidCloser: DidCloser {
  struct Frame: Equatable {
    let dids: [String]
    let mailbox: String?
  }

  private struct State {
    var frames: [Frame] = []
    var answers: [CloseAnswer] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var frames: [Frame] { state.withLock { $0.frames } }

  /// The DIDs of every frame sent so far, in order.
  var presented: [String] { frames.flatMap(\.dids) }

  func answer(_ answers: CloseAnswer...) { state.withLock { $0.answers += answers } }

  func close(_ closings: [Data], mailbox: String?) async throws -> CloseAnswer {
    let dids = closings.map { String(decoding: $0, as: UTF8.self).dropFirst("closing:".count) }
    return state.withLock { state in
      state.frames.append(Frame(dids: dids.map(String.init), mailbox: mailbox))
      if !state.answers.isEmpty { return state.answers.removeFirst() }
      return .answered(Array(repeating: .ok, count: closings.count), retryAfterSeconds: nil)
    }
  }
}

/// The removal's closings over a database, asking for nothing.
func owedCloses(
  _ storage: TestDatabase, wire: any DidCloser = FakeDidCloser(),
  mailboxes: Set<String> = [], closed: Set<String> = [],
  maximum: @escaping @Sendable () -> Bool = { false },
  clock: any NyxClock = SystemClock()
) -> OwedCloses {
  OwedCloses(
    closings: ClosingStore(database: storage.database), wire: wire,
    isMailbox: { mailboxes.contains($0) }, isClosed: { closed.contains($0) }, maximum: maximum,
    ask: {}, clock: clock)
}
