import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxData

private final class RecordingFunding: PayFunding {
  private let lists = OSAllocatedUnfairLock(initialState: [[String]]())
  var forgotten: [[String]] { lists.withLock { $0 } }

  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult { .funded }
  func forgetMarks(of dids: [String]) async { lists.withLock { $0.append(dids) } }
}

/// The end of a mailbox: local at once, the mediator told later at a random due time, one close per
/// turn of the sweep and per gap.
@Suite(.timeLimit(.minutes(1)))
struct MailboxCloserTests {
  static let mailbox = "did:peer:2.EzMailbox"
  static let other = "did:peer:2.EzOther"
  static let peer = "did:peer:2.EzPeer"
  static let hour: Int64 = 3_600_000

  let db: TestDatabase
  let channel = RecordingMailboxChannel()
  fileprivate let funding = RecordingFunding()
  let clock = OSAllocatedUnfairLock(initialState: Int64(0))

  init() async throws {
    db = try TestDatabase()
    for (did, byte) in [(Self.mailbox, UInt8(3)), (Self.other, UInt8(4))] {
      try await store.insert(
        MailboxRecord(did: did, wakeKey: Data(repeating: byte, count: 32), state: .active))
    }
  }

  private var store: MailboxStore { MailboxStore(database: db.database) }

  let removedKeys = OSAllocatedUnfairLock(initialState: [String]())

  private func closer() -> MailboxCloser {
    let clock = clock
    let removedKeys = removedKeys
    return MailboxCloser(
      store: store, channel: channel, funding: funding,
      removeKeys: { did in removedKeys.withLock { $0.append(did) } }, delay: { 5 * Self.hour },
      gap: { 30 * 60_000 }, now: { clock.withLock { $0 } })
  }

  private func at(_ moment: Int64) { clock.withLock { $0 = moment } }

  @Test(
    "a close is local at once: the row is closed, the marks are forgotten, the mediator is not told"
  )
  func localAtOnce() async throws {
    await closer().closeMailbox(ourDid: Self.mailbox, peerDids: [Self.peer])

    #expect(channel.closed.isEmpty)
    #expect(try await store.get(did: Self.mailbox)?.state == .closed)
    #expect(
      try await store.all().filter {
        $0.state != .closed && $0.wakeKey == Data(repeating: 3, count: 32)
      }
      .isEmpty)
    #expect(funding.forgotten == [[Self.mailbox, Self.peer]])
  }

  @Test("the mediator is told only once the due time has come, one mailbox per gap")
  func paced() async throws {
    let closer = closer()
    await closer.closeMailbox(ourDid: Self.mailbox, peerDids: [])
    await closer.closeMailbox(ourDid: Self.other, peerDids: [])

    at(5 * Self.hour - 1)
    #expect(await closer.closeNextDue() == false)

    at(5 * Self.hour)
    #expect(await closer.closeNextDue())
    #expect(channel.closed.count == 1)
    #expect(await closer.closeNextDue() == false)

    at(5 * Self.hour + 30 * 60_000)
    #expect(await closer.closeNextDue())
    #expect(Set(channel.closed) == [Self.mailbox, Self.other])
    #expect(await closer.closeNextDue() == false)
  }

  @Test("a close that came due while the app was closed gets a new spread, not an instant send")
  func overdueRowsAreSpread() async throws {
    await closer().closeMailbox(ourDid: Self.mailbox, peerDids: [])
    at(20 * Self.hour)
    let fresh = closer()

    #expect(await fresh.closeNextDue())
    #expect(channel.closed.isEmpty)
    #expect(try await store.closeDue(now: 24 * Self.hour) == nil)
    at(25 * Self.hour)
    #expect(await fresh.closeNextDue())
    #expect(channel.closed == [Self.mailbox])
  }

  @Test(
    "an unconfirmed close is asked again after a new wait, a confirmed one is never dialled again")
  func retriesThenEnds() async throws {
    channel.scriptClose(false)
    let closer = closer()
    await closer.closeMailbox(ourDid: Self.mailbox, peerDids: [])

    at(5 * Self.hour)
    #expect(await closer.closeNextDue())
    #expect(try await store.dialableDids().contains(Self.mailbox))
    // Closed here and not yet at the mediator: its link still comes up
    #expect(try await !store.isOver(did: Self.mailbox))

    at(10 * Self.hour)
    #expect(await closer.closeNextDue())
    #expect(channel.closed == [Self.mailbox, Self.mailbox])
    #expect(!(try await store.dialableDids().contains(Self.mailbox)))
    #expect(try await store.isOver(did: Self.mailbox))
  }

  @Test("a close waits while a chat-delete from that DID is still queued")
  func waitsForQueuedFrames() async throws {
    let closer = closer()
    await closer.closeMailbox(ourDid: Self.mailbox, peerDids: [])
    try await ChatDeleteOutboxStore(database: db.database).enqueue(
      ChatDeleteOutboxRecord(ourDid: Self.mailbox, peerDid: Self.peer, queuedAt: 0))

    at(6 * Self.hour)
    #expect(await closer.closeNextDue() == false)
    #expect(channel.closed.isEmpty)
  }

  @Test("a DID that is no mailbox only forgets its marks")
  func notAMailbox() async throws {
    await closer().closeMailbox(ourDid: "did:peer:2.EzPairwise", peerDids: [Self.peer])

    #expect(funding.forgotten == [["did:peer:2.EzPairwise", Self.peer]])
    at(99 * Self.hour)
    #expect(await closer().closeNextDue() == false)
  }

  @Test(
    "an orphan is closed only when found nameless twice a day apart, and a named one is cleared")
  func orphansNeedTwoSightings() async throws {
    let closer = closer()
    at(1_000)
    await closer.collectOrphans(named: [Self.other], chatIds: [])
    #expect(try await store.get(did: Self.mailbox)?.state == .active)

    at(1_000 + 86_400_000 - 1)
    await closer.collectOrphans(named: [Self.other], chatIds: [])
    #expect(try await store.get(did: Self.mailbox)?.state == .active)

    at(1_000 + 86_400_000)
    await closer.collectOrphans(named: [Self.other], chatIds: [])
    #expect(try await store.get(did: Self.mailbox)?.state == .closed)
    #expect(try await store.get(did: Self.other)?.state == .active)
  }

  @Test(
    "a mailbox named again is forgotten as an orphan, and a rotation's mailbox lives with its chat")
  func namedAgainAndRotations() async throws {
    try await store.insert(
      MailboxRecord(
        did: "did:peer:2.EzNew", conversation: "chat-1", wakeKey: Data(repeating: 5, count: 32),
        state: .pending, oldDid: "did:peer:2.EzOld"))
    let closer = closer()
    at(1_000)
    await closer.collectOrphans(named: [], chatIds: ["chat-1"])
    #expect(try await store.get(did: Self.mailbox)?.orphanSeenAt == 1_000)
    #expect(try await store.get(did: "did:peer:2.EzNew")?.orphanSeenAt == 0)

    await closer.collectOrphans(named: [Self.mailbox], chatIds: ["chat-1"])
    #expect(try await store.get(did: Self.mailbox)?.orphanSeenAt == 0)

    at(1_000 + 86_400_000)
    await closer.collectOrphans(named: [], chatIds: [])
    await closer.collectOrphans(named: [], chatIds: [])
    #expect(try await store.get(did: "did:peer:2.EzNew")?.orphanSeenAt == 1_000 + 86_400_000)
  }

  @Test("a mailbox its chat is moving back from is named by the move, and not closed as an orphan")
  func movingBackIsNamed() async throws {
    try await store.bindMoveBack(did: Self.mailbox, newDid: "did:peer:2.EzMain")
    let closer = closer()
    at(1_000)
    await closer.collectOrphans(named: [Self.other], chatIds: [])
    at(1_000 + 3 * 86_400_000)
    await closer.collectOrphans(named: [Self.other], chatIds: [])

    #expect(try await store.get(did: Self.mailbox)?.orphanSeenAt == 0)
    #expect(try await store.get(did: Self.mailbox)?.state == .active)
  }

  @Test("the keys of a mailbox go once the mediator confirmed its close, and not before")
  func keysGoWithTheConfirmedClose() async throws {
    channel.scriptClose(false)
    let closer = closer()
    await closer.closeMailbox(ourDid: Self.mailbox, peerDids: [])

    at(5 * Self.hour)
    #expect(await closer.closeNextDue())
    #expect(removedKeys.withLock { $0 }.isEmpty)

    at(10 * Self.hour)
    #expect(await closer.closeNextDue())
    #expect(removedKeys.withLock { $0 } == [Self.mailbox])
  }
}
