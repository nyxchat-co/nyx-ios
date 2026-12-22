import Foundation
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `eraseAtOrganisation`: the source's delete for everyone of a whistle goes to the organisation.
extension WhistleRepositoryImplTests {
  @Test("should send the erase bare from the whistle DID to the organisation's opener DID")
  func sendsEraseToTheOpener() async throws {
    // Given an active thread, whose organisation the directory knows
    try await givenActiveThread()
    cacheDirectory()

    // When
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then the frame is the whistle-erase fixture's shape, to the opener and not the thread DID
    #expect(result.successValue != nil)
    let sent = try #require(wire.sent.last)
    #expect(sent.to == WhistleRepositoryImplFixture.openerDid)
    let envelope = try JSONObject(parsing: sent.envelope)
    #expect(envelope.optString("type") == "https://didcomm.org/navia-whistle/1.0/erase")
    #expect(envelope.optString("from") == WhistleRepositoryImplFixture.whistleDid)
    #expect(envelope.optJSONArray("to")?.optString(0) == WhistleRepositoryImplFixture.openerDid)
    // Nothing is deleted here: the caller does that once the request was taken
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
  }

  @Test("should queue nothing and report an error when the mediator does not take the erase")
  func leavesTheThreadWhenTheEraseFails() async throws {
    // Given
    let row = try await givenActiveThread()
    cacheDirectory()
    wire.answer = .failed(reason: "socket dropped")

    // When
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then
    #expect(result.appError?.kind == .networkError)
    try await expectUntouched(row)
  }

  @Test("should report an error and send nothing when the organisation's opener DID is unknown")
  func noOpenerDid() async throws {
    // Given an active thread whose organisation the directory lists: the erase goes out
    let row = try await givenActiveThread()
    orgDirectory.stub { $0.observeDirectory = { WhistleRepositoryImplFixture.cachedDirectory() } }
    let control = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)
    #expect(control.successValue != nil)
    #expect(wire.sent.count == 1)

    // When the directory no longer lists it
    orgDirectory.stub {
      $0.observeDirectory = {
        AsyncStream { continuation in
          continuation.yield(nil)
          continuation.finish()
        }
      }
    }
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then nothing more is sent and the thread stays
    #expect(result.appError?.kind == .networkError)
    #expect(wire.sent.count == 1)
    try await expectUntouched(row)
  }

  @Test("should report an error and send nothing when the link never comes up")
  func linkNeverComesUp() async throws {
    // Given an active thread whose whistle link is down
    let row = try await givenActiveThread()
    cacheDirectory()
    wire.carry(WhistleRepositoryImplFixture.whistleDid, up: false)

    // When
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then
    #expect(result.appError?.kind == .networkError)
    #expect(wire.sent.isEmpty)
    try await expectUntouched(row)
  }

  @Test("should refuse a conversation that is not a whistle, and send nothing")
  func refusesAChatThatIsNotAWhistle() async throws {
    // Given a direct chat in the same table
    try await storage.conversations.insertConversation(
      WhistleRepositoryImplFixture.pendingEntity(
        peerDid: WhistleRepositoryImplFixture.threadDid, status: .active, type: .direct))

    // When
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then
    #expect(result.successValue == nil)
    #expect(wire.sent.isEmpty)
  }

  @Test("should not ask for the erase of a closed whistle")
  func refusesAClosedWhistle() async throws {
    // Given
    try await givenActiveThread(status: .closed)

    // When
    let result = await repository.eraseAtOrganisation(
      conversationId: WhistleRepositoryImplFixture.conversationId)

    // Then
    #expect(result.successValue == nil)
    #expect(wire.sent.isEmpty)
  }
}
