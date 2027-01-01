import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A message that waits to go out and whose time has run out: the chat list drops its preview with
/// no other write, the linked devices are not told of it, and a row the sweep deleted is not sent.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplWaitingTests {
  private static let chatId = "direct-conversation-1"
  private static let ourDid = "did:key:zOurPairwise000000000"
  private static let bobDid = "did:key:zBobPairwise000000000"

  private let harness: MessageHarness
  private let sync = RecordingSync()

  init() async throws {
    harness = try MessageHarness(wallMillis: 5_000)
    harness.repository.setSyncRecorder(sync)
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    try await harness.db.insert(
      conversationRecord(
        id: Self.chatId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private func waiting(expiresAt: Int64?) -> Message {
    var stored = message(
      "wait", in: Self.chatId, from: Self.ourDid, content: "zdravo", at: 2_000, status: .sending)
    stored.ttlSecs = 60
    stored.expiresAt = expiresAt
    return stored
  }

  @Test("the preview of a waiting message goes when its time passes, with no other write")
  func previewGoesAtItsTime() async throws {
    let now = Int64(Date().timeIntervalSince1970)
    let runsOut = (now + 2) * 1_000
    harness.wallClock.setWall(Date(timeIntervalSince1970: Double(now)))
    try await harness.db.store(waiting(expiresAt: runsOut))
    var stream = harness.repository.getConversations().makeAsyncIterator()

    let before = try await stream.next()
    #expect(before?.first?.lastMessage?.id == "wait")

    // The wake-up reads the repository's clock, which a test moves
    harness.wallClock.setWall(Date(timeIntervalSince1970: Double(runsOut / 1_000 + 1)))
    var after = try await stream.next()
    while after?.first?.lastMessage != nil { after = try await stream.next() }

    #expect(after?.first?.lastMessage == nil)
  }

  @Test("the linked devices are told of a send only while the message has time left")
  func syncSkipsAPastTime() async throws {
    for (expiresAt, told) in [(nil, true), (Int64.max, true), (1, false)] as [(Int64?, Bool)] {
      try await harness.db.messages.deleteMessageById("wait")
      let stored = waiting(expiresAt: expiresAt)
      try await harness.db.store(stored)
      let before = sync.calls.count

      await harness.repository.recordSent(stored)

      #expect((sync.calls.count - before == 1) == told)
    }
  }

  @Test("the linked devices hear when a message left: its sent_at, or now while it settles")
  func syncSaysWhenItLeft() async throws {
    harness.wallClock.setWall(Date(timeIntervalSince1970: 7))
    for (sentAt, said) in [(nil, 7_000), (3_000, 3_000)] as [(Int64?, Int64)] {
      try await harness.db.messages.deleteMessageById("wait")
      let stored = waiting(expiresAt: nil)
      var row = MessageMapper.toEntity(stored)
      row.sentAt = sentAt
      try await harness.db.messages.insertMessage(row)

      await harness.repository.recordSent(stored)

      #expect(sync.sentTimes.last == said)
    }
  }

  @Test("a row the sweep deleted is not sent")
  func deletedRowIsNotSent() async throws {
    // Its clock ran, and its row is gone: no copy goes out, and none is backed up
    let sent = try await harness.repository.dispatch(waiting(expiresAt: 1))

    #expect(sent.id == "wait")
    #expect(harness.navia.inserts.isEmpty)
    #expect(try await harness.db.status(of: "wait") == nil)
  }
}
