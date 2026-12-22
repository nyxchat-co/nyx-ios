import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// What a peer send comes to with the mediator's answer to its forward (wire 2.0): `sent` only on
/// the ACK of the forward id, a refusal never `sent`, `update_required` held for the update and
/// `rate_limited` held outside the shared queues.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplMediatorAnswerTests {
  static let directId = "direct-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func outgoingMessage() -> Message {
    message(Self.messageId, in: Self.directId, from: Self.ourDid, content: "zdravo", at: 1_000)
  }

  @Test("should settle a message SENT once the mediator ACKs its forward")
  func ackedIsSent() async throws {
    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then
    #expect(result.status == .sent)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test("should never settle a message SENT when the mediator NACKs its forward")
  func nackedIsNeverSent() async throws {
    // Given a mediator that refuses the forward
    let refusal = MediatorNackedError(code: .forbidden, retryAfterSeconds: nil)
    harness.socket.stub { $0.sendRouted = { _ in throw refusal } }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the row is FAILED, for the outbox, and was written once
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test("should settle a message FAILED when the mediator's answer never comes")
  func unansweredIsFailed() async throws {
    // Given a write the socket refuses, as when the connection drops before the answer
    harness.socket.stub { $0.sendRouted = { _ in throw TestFailure("connection reset") } }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  @Test("should keep a message SENDING, not FAILED, while the mediator asks for an update")
  func updateRequiredHolds() async throws {
    // Given the mediator refuses this build
    harness.socket.updateRequired = UpdateRequired(minClient: 99)
    harness.socket.stub {
      $0.sendRouted = { _ in
        throw MediatorNackedError(code: .updateRequired, retryAfterSeconds: nil)
      }
      $0.claimUpdateRequiredProbe = { true }
    }

    // When the one probe send of the interval goes out and is NACKed again
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the row waits for the update: it is neither FAILED nor SENT, and costs no retry
    #expect(result.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
  }

  @Test("should not even write a send while the update is required and no probe is due")
  func updateRequiredWritesNothing() async throws {
    // Given
    harness.socket.updateRequired = UpdateRequired(minClient: 99)
    harness.socket.stub { $0.claimUpdateRequiredProbe = { false } }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the message stays queued, as SENDING, and nothing reached the socket
    #expect(result.status == .sending)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should leave a message FAILED for the outbox when rate_limited asks for a long wait")
  func longRateLimitIsNotWaitedOut() async throws {
    // Given a refusal for an hour: a full queue or a spent daily quota
    harness.socket.stub {
      $0.sendRouted = { _ in throw MediatorNackedError(code: .rateLimited, retryAfterSeconds: 3_600)
      }
    }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the send did not sleep on it, and was written once
    #expect(result.status == .failed)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test("should hold a rate_limited send for its retry_after_s and send it again under a new id")
  func shortRateLimitIsHeldAndResent() async throws {
    // Given a mediator that refuses the first forward for a second and takes the second
    let writes = OSAllocatedUnfairLock(initialState: 0)
    harness.socket.stub {
      $0.sendRouted = { _ in
        let attempt = writes.withLock { count in
          count += 1
          return count
        }
        if attempt == 1 { throw MediatorNackedError(code: .rateLimited, retryAfterSeconds: 1) }
      }
    }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the message went out the second time, and the row is SENT
    #expect(result.status == .sent)
    #expect(harness.sentMessages.count == 2)
    #expect(harness.navia.packs.count == 2)
  }
}
