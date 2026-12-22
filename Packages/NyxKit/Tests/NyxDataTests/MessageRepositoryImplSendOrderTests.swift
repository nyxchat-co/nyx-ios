import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The order a conversation's messages reach the wire when the socket is re-authenticating: ported
/// from nyx-android's `MessageRepositoryImplSendOrderTest`.
///
/// A recipient orders messages by arrival: the envelope carries no send time. So the order frames
/// leave this device in is the order the conversation reads in on the other side. Two things can
/// reorder them around a reconnect. Sends that wait for the socket all wake on the same change, and
/// the Navia pack after it finishes in any order. And a send that goes out on the reconnect itself
/// would overtake an older message that failed earlier and that the outbox replays two seconds
/// later.
///
/// The socket here keeps `WebSocketRepository.awaitConnected(timeoutMs:)`' contract on a
/// `TestClock`, and a slow Navia pack is one held at a gate. Each frame is recorded as
/// `messageId>recipientDid`. Where Android's `runTest` starts its coroutines in call order, these
/// tests start each send once the one before it is waiting.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplSendOrderTests {
  static let directId = "direct-conversation-1"
  static let otherDirectId = "direct-conversation-2"
  static let groupId = "group-conversation-1"
  static let firstId = "message-uuid-1"
  static let secondId = "message-uuid-2"
  static let thirdId = "message-uuid-3"
  static let olderId = "message-uuid-0"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let carolDid = "did:key:zCarolPairwise0000000"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let bobGroupDid = "did:key:zBobGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"

  let harness: MessageHarness

  /// The clock the socket's bounded wait runs on.
  let socketClock = TestClock()

  /// Every frame the socket accepted, in the order it accepted them.
  let wire = Timeline()

  /// Messages whose socket write is refused.
  let refusedWrites = OSAllocatedUnfairLock(initialState: Set<String>())

  /// The gate a slow pack waits at.
  let slowPack = TestGate()

  init() async throws {
    // Starts down: every case begins in a reconnect
    harness = try MessageHarness(connected: false)
    let socket = harness.socket
    let socketClock = socketClock
    let wire = wire
    let refusedWrites = refusedWrites
    socket.stub {
      // WebSocketRepositoryImpl.awaitConnected, on the test clock
      $0.awaitConnected = { [weak socket] timeoutMs in
        guard let socket else { return false }
        return try await withTimeoutOrNil(.milliseconds(timeoutMs), clock: socketClock) {
          for await connected in socket.observeIsConnected() where connected { return true }
          return false
        } ?? false
      }
      $0.sendRouted = { routed in
        let frame = routed.frame
        let messageId = String(frame.prefix { $0 != ">" })
        if refusedWrites.withLock({ $0.contains(messageId) }) {
          throw TestFailure("the socket refused the frame")
        }
        wire.record(frame)
      }
    }
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    try await harness.db.insert(
      directConversation(Self.directId, peerDid: Self.bobDid),
      directConversation(Self.otherDirectId, peerDid: Self.carolDid),
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourGroupDid, "Alice", isCurrentUser: true),
          participant(Self.bobGroupDid, "Bob", isCurrentUser: false),
          participant(Self.carolGroupDid, "Carol", isCurrentUser: false),
        ]))
    harness.groups.stub {
      $0.getOurGroupDid = { _ in Self.ourGroupDid }
      $0.getOtherMemberDids = { _ in [Self.bobGroupDid, Self.carolGroupDid] }
    }
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  // MARK: - Sends that wait on one reconnect

  @Test("two sends waiting on one reconnect leave in the order they were called")
  func twoWaitingSendsLeaveInCallOrder() async throws {
    // Given the first message's pack is the slower one, as Navia FFI calls can be
    harness.navia.hold(Self.firstId, at: slowPack)

    // When both are sent while the socket re-authenticates
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await waitUntil { harness.connectionWaits.count == 1 })
    let second = send(Self.secondId, in: Self.directId, at: 2_000)
    try #require(await waitUntil { queued(in: Self.directId) == 1 })
    #expect(wire.events.isEmpty)

    // And the socket authenticates, while the first pack takes its time
    harness.socket.connected = true
    try #require(await waitUntil { harness.navia.chatPacks.count == 1 })
    #expect(queued(in: Self.directId) == 1)
    slowPack.open()

    // Then both go out, in the order the user wrote them
    #expect(try await first.value.status == .sent)
    #expect(try await second.value.status == .sent)
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)", "\(Self.secondId)>\(Self.bobDid)"])
  }

  @Test("two group messages waiting on one reconnect fan out in the order they were called")
  func twoWaitingGroupMessagesFanOutInCallOrder() async throws {
    // Given
    harness.navia.hold(Self.firstId, at: slowPack)

    // When
    let first = send(Self.firstId, in: Self.groupId, at: 1_000, from: Self.ourGroupDid)
    try #require(await waitUntil { harness.connectionWaits.count == 1 })
    let second = send(Self.secondId, in: Self.groupId, at: 2_000, from: Self.ourGroupDid)
    try #require(await waitUntil { queued(in: Self.groupId) == 1 })
    harness.socket.connected = true
    try #require(await waitUntil { harness.navia.chatPacks.count == 1 })
    slowPack.open()

    // Then every member gets the first message before the second
    #expect(try await first.value.status == .sent)
    #expect(try await second.value.status == .sent)
    #expect(
      wire.events == [
        "\(Self.firstId)>\(Self.bobGroupDid)",
        "\(Self.firstId)>\(Self.carolGroupDid)",
        "\(Self.secondId)>\(Self.bobGroupDid)",
        "\(Self.secondId)>\(Self.carolGroupDid)",
      ])
  }

  @Test("a slow send holds up no other conversation")
  func aSlowSendHoldsUpNoOtherConversation() async throws {
    // Given an authenticated socket and a slow pack in one chat
    harness.socket.connected = true
    harness.navia.hold(Self.firstId, at: slowPack)

    // When a message goes to another chat while it packs
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await waitUntil { harness.navia.chatPacks.count == 1 })
    let other = try await repository.sendMessage(
      message(Self.secondId, in: Self.otherDirectId, from: Self.ourDid, at: 2_000))
    slowPack.open()

    // Then the other chat's message does not wait for it
    #expect(try await first.value.status == .sent)
    #expect(other.status == .sent)
    #expect(wire.events == ["\(Self.secondId)>\(Self.carolDid)", "\(Self.firstId)>\(Self.bobDid)"])
  }

  @Test("a send cancelled while queued settles FAILED and leaves the queue working")
  func aSendCancelledWhileQueuedSettlesFailed() async throws {
    // Given a second message queued behind one that waits for the socket
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await waitUntil { harness.connectionWaits.count == 1 })
    let second = send(Self.secondId, in: Self.directId, at: 2_000)
    try #require(await waitUntil { queued(in: Self.directId) == 1 })

    // When the queued one is cancelled
    second.cancel()
    _ = await second.result

    // Then its row goes to the outbox rather than spinning in SENDING
    #expect(try await harness.db.status(of: Self.secondId) == MessageStatus.failed.rawValue)

    // And the queue still serves the send ahead of it and the ones after it
    harness.socket.connected = true
    #expect(try await first.value.status == .sent)
    #expect(
      try await repository.sendMessage(
        message(Self.thirdId, in: Self.directId, from: Self.ourDid, at: 3_000)
      ).status == .sent)
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)", "\(Self.thirdId)>\(Self.bobDid)"])
  }

  // MARK: - Sends behind an older failed message

  @Test(
    "a send that waited stays SENDING, and the next one is held behind it without a second wait")
  func aWaitingSendIsHeldAndTheNextOneBehindIt() async throws {
    // Given the first message of an outage waited out its bound and stays SENDING for the
    // connection
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await socketClock.waitForSleepers(1))
    socketClock.advance(by: AppConstants.WebSocket.sendWaitForAuth)
    #expect(try await first.value.status == .sending)
    #expect(try await harness.db.status(of: Self.firstId) == MessageStatus.sending.rawValue)

    // When the user writes again while the socket is still down, and the socket then comes back
    let startedAt = socketClock.now
    let second = send(Self.secondId, in: Self.directId, at: 2_000)
    let secondResult = try await second.value
    harness.socket.connected = true

    // Then the second was held at once, behind the first, and nothing went out on the reconnect
    // ahead of the replay
    #expect(secondResult.status == .sending)
    #expect(socketClock.now == startedAt)
    #expect(harness.connectionWaits.count == 1)
    #expect(wire.events.isEmpty)
    #expect(harness.navia.packs.isEmpty)

    // When the connection's sweep replays the held rows from SENDING
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.firstId, Self.secondId])
    try await replayOutbox()

    // Then the recipient gets them in the order they were written
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)", "\(Self.secondId)>\(Self.bobDid)"])
  }

  @Test("a held row that another attempt is sending is not failed under it")
  func aHeldRowInFlightIsNotFailed() async throws {
    // Given a message written offline and held for the connection
    try await holdFirst()

    // When the outbox settles it while a send holds it
    try await repository.tracked(Self.firstId) { _ in
      try await repository.failHeld(messageId: Self.firstId)
    }

    // Then it is left to that send, and settles FAILED once no send holds it
    #expect(try await harness.db.status(of: Self.firstId) == MessageStatus.sending.rawValue)
    try await repository.failHeld(messageId: Self.firstId)
    #expect(try await harness.db.status(of: Self.firstId) == MessageStatus.failed.rawValue)
  }

  @Test("a held row is never FAILED between the connection authenticating and its replay")
  func aHeldRowNeverReadsFailed() async throws {
    // Given a message written offline and held for the connection
    try await holdFirst()

    // When the connection authenticates and the sweep reads what is held
    harness.socket.connected = true
    let held = try await repository.heldOfflineMessages()

    // Then the row is still SENDING, so the bubble never shows the retry cue, and the outbox sees
    // nothing FAILED to claim
    #expect(held.map(\.id) == [Self.firstId])
    #expect(try await harness.db.status(of: Self.firstId) == MessageStatus.sending.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)

    // And its replay goes out from SENDING and settles it
    #expect(try await repository.resendHeld(messageId: Self.firstId)?.status == .sent)
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)"])
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("a send made after the socket is back but before the sweep replays behind the held one")
  func aSendBeforeTheSweepGoesBehindTheHeldOne() async throws {
    // Given a message held for the connection, and the socket back before the sweep runs
    try await holdFirst()
    harness.socket.connected = true

    // When the user writes again in that window
    let second = try await repository.sendMessage(
      message(Self.secondId, in: Self.directId, from: Self.ourDid, at: 2_000))

    // Then it is held behind the first, and nothing went out ahead of it
    #expect(second.status == .sending)
    #expect(wire.events.isEmpty)

    // And the replay keeps the order they were written
    try await replayOutbox()
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)", "\(Self.secondId)>\(Self.bobDid)"])
  }

  @Test("a send that waited defers to the outbox when its conversation holds an older FAILED row")
  func aWaitingSendDefersToAnOlderFailedRow() async throws {
    // Given an older message the outbox holds FAILED, and the socket down
    try await harness.db.store(failedRow(Self.olderId, in: Self.directId, at: 500))

    // When the user writes while the socket is down, and the socket then comes back
    let startedAt = socketClock.now
    let second = send(Self.secondId, in: Self.directId, at: 2_000)
    let secondResult = try await second.value
    harness.socket.connected = true

    // Then it joined the outbox at once, behind the older one, and nothing went out ahead of the
    // replay
    #expect(secondResult.status == .failed)
    #expect(socketClock.now == startedAt)
    #expect(wire.events.isEmpty)

    // When the outbox replays
    try await replayOutbox()

    // Then the recipient gets them in the order they were written
    #expect(wire.events == ["\(Self.olderId)>\(Self.bobDid)", "\(Self.secondId)>\(Self.bobDid)"])
  }

  @Test(
    "a send that arrived while the socket was down stays behind an older message that failed ahead of it"
  )
  func anOfflineArrivalStaysBehindAnOlderFailure() async throws {
    // Given two messages sent during a reconnect, and a socket that refuses the first write
    refusedWrites.withLock { _ = $0.insert(Self.firstId) }
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await waitUntil { harness.connectionWaits.count == 1 })
    let second = send(Self.secondId, in: Self.directId, at: 2_000)
    try #require(await waitUntil { queued(in: Self.directId) == 1 })

    // When the socket authenticates, the first write fails, and the second's turn comes with the
    // socket up
    harness.socket.connected = true

    // Then the second follows the first into the outbox instead of overtaking it
    #expect(try await first.value.status == .failed)
    #expect(try await second.value.status == .failed)
    #expect(wire.events.isEmpty)

    // And the replay keeps the order they were written
    refusedWrites.withLock { $0.removeAll() }
    try await replayOutbox()
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)", "\(Self.secondId)>\(Self.bobDid)"])
  }

  @Test("a send made while the socket is up goes out despite an older failed message")
  func aSendWhileUpGoesOutDespiteAnOlderFailure() async throws {
    // Given an authenticated socket and an old message the outbox may already have given up on
    try await harness.db.store(failedRow(Self.olderId, in: Self.directId, at: 500))
    harness.socket.connected = true

    // When
    let result = try await repository.sendMessage(
      message(Self.firstId, in: Self.directId, from: Self.ourDid, at: 1_000))

    // Then a live conversation is never held back by its outbox
    #expect(result.status == .sent)
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)"])
  }

  @Test("a waiting send defers only to an older failed message in its own conversation")
  func aWaitingSendDefersOnlyWithinItsConversation() async throws {
    // Given an older failed message in another chat, and a newer one in this chat
    try await harness.db.store(failedRow(Self.olderId, in: Self.otherDirectId, at: 500))
    try await harness.db.store(failedRow(Self.thirdId, in: Self.directId, at: 3_000))

    // When a message waits for the socket and the socket authenticates
    let sending = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await waitUntil { harness.connectionWaits.count == 1 })
    harness.socket.connected = true

    // Then it goes out on the reconnect
    #expect(try await sending.value.status == .sent)
    #expect(wire.events == ["\(Self.firstId)>\(Self.bobDid)"])
  }

  // MARK: - Helpers

  /// What the outbox sweep does once the socket is back: the held rows from SENDING and the failed
  /// ones, in the order they were written.
  private func replayOutbox() async throws {
    harness.socket.connected = true
    let held = try await repository.heldOfflineMessages()
    let outbox = (held + (try await repository.getFailedMessages())).enumerated()
      .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
      .map(\.element)
    for message in outbox {
      if message.status == .sending {
        _ = try await repository.resendHeld(messageId: message.id)
      } else {
        _ = try await repository.resendMessage(messageId: message.id)
      }
    }
  }

  /// Writes the first message while the socket is down, which holds it `sending`.
  private func holdFirst() async throws {
    let first = send(Self.firstId, in: Self.directId, at: 1_000)
    try #require(await socketClock.waitForSleepers(1))
    socketClock.advance(by: AppConstants.WebSocket.sendWaitForAuth)
    try #require(try await first.value.status == .sending)
  }

  /// Sends a new message in a task of its own.
  private func send(
    _ id: String, in conversationId: String, at timestamp: Int64, from senderId: String = ourDid
  ) -> Task<Message, any Error> {
    let outgoing = message(
      id, in: conversationId, from: senderId, content: "poruka \(id)", at: timestamp)
    return Task { [repository] in try await repository.sendMessage(outgoing) }
  }

  /// How many sends of `conversationId` wait for their turn in its send queue.
  private func queued(in conversationId: String) -> Int {
    repository.sendQueues.waiterCount(for: CodeUnitKey(conversationId))
  }

  private func failedRow(_ id: String, in conversationId: String, at timestamp: Int64) -> Message {
    message(
      id, in: conversationId, from: Self.ourDid, content: "poruka \(id)", at: timestamp,
      status: .failed)
  }

  private func directConversation(_ id: String, peerDid: String) -> ConversationRecord {
    conversationRecord(
      id: id, name: "Peer",
      participants: [
        participant(Self.ourDid, "Alice", isCurrentUser: true),
        participant(peerDid, "Peer", isCurrentUser: false),
      ])
  }
}
