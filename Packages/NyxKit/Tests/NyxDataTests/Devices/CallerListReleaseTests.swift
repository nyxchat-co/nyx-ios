import Foundation
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing
import os

@testable import NyxData

/// A live offer releases the device list its caller is owed, and nothing else does.
@Suite(.timeLimit(.minutes(1)))
struct CallerListReleaseTests {
  struct Case: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let released: Bool
    var ageMs: Int64 = 0
    var main = true
    var maximum = false
    var owed = true
  }

  private static let caller = "did:peer:2.caller-device"

  private static let cases: [Case] = [
    Case(testDescription: "a live offer", released: true, ageMs: 9_999),
    Case(testDescription: "an offer from the queue", released: false, ageMs: 10_000),
    Case(testDescription: "on a linked device", released: false, main: false),
    Case(testDescription: "at Maximum", released: false, maximum: true),
    // A release with no row would stay, and the next list queued would leave by itself
    Case(testDescription: "no list owed", released: false, owed: false),
  ]

  @Test(
    "only a live offer on the main device below Maximum releases a list that is owed",
    arguments: cases)
  func release(_ row: Case) async throws {
    let storage = try TestDatabase()
    try await storage.insert(
      conversationRecord(
        id: "c1", participants: [participant("did:peer:2.me", "Me", isCurrentUser: true)]))
    let outbox = MessageControlOutboxStore(database: storage.database)
    if !row.main {
      try await storage.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "l-ours",
          linkPeerDid: "l-peer"))
    }
    if row.owed {
      try await outbox.enqueue(
        MessageControlOutboxRecord(
          kind: ControlOutboxKind.devices.rawValue, conversationId: "c1",
          recipientDid: Self.caller, queuedAt: 1))
    }
    let released = OSAllocatedUnfairLock<[String]>(initialState: [])
    let release = CallerListRelease(
      directory: storage.devices, outbox: outbox, maximum: { row.maximum },
      release: { conversationId, recipient in
        released.withLock { $0.append("\(conversationId) \(recipient)") }
      })

    await release.offered(conversationId: "c1", caller: Self.caller, ageMs: row.ageMs)

    #expect(released.withLock { $0 } == (row.released ? ["c1 \(Self.caller)"] : []))
  }
}
