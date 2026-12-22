import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The tests of `WhistleRepositoryImplTests` on opening: refusals; wire limits
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle").
extension WhistleRepositoryImplTests {
  // MARK: Opening: refusals

  @Test("should refuse to open a whistle to an inactive organisation")
  func refusesInactive() async throws {
    // Given an organisation that verified fine but has stopped taking whistles
    answerOrganization(.success(WhistleRepositoryImplFixture.organization(active: false)))

    // When
    let result = await open()

    // Then nothing is minted, advertised or sent
    #expect(result.appError?.kind == .organizationInactive)
    #expect(navia.calls.isEmpty)
    #expect(wire.sent.isEmpty)
  }

  @Test("should surface a directory that cannot be reached")
  func surfacesUnreachableDirectory() async throws {
    // Given
    answerOrganization(.error(.directoryUnavailable()))

    // When
    let result = await open()

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(wire.sent.isEmpty)
  }

  @Test("should surface a directory entry that did not verify")
  func surfacesUnverifiedEntry() async throws {
    // Given
    answerOrganization(.error(.directorySignatureInvalid()))

    // When
    let result = await open()

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
    #expect(wire.sent.isEmpty)
  }

  @Test("should drop the pending record and send nothing when the conversation cannot be created")
  func dropsPendingWhenConversationFails() async throws {
    // Given a database that refuses the conversation row
    messageRepository.stub { $0.createConversation = { _ in throw TestFailure("disk full") } }

    // When
    let result = await open()

    // Then the pending record goes with it, and nothing reaches the organisation
    #expect(result.appError?.kind == .databaseError)
    let nonce = try capturedStoredNonce()

    #expect(navia.calls.contains(.removeSecureData(category: "pending_whistles", key: nonce)))
    #expect(wire.sent.isEmpty)
  }

  @Test(
    """
    should hand the caller its cancellation while creating the whistle conversation, as the \
    cause of the open's error
    """)
  func cancellationCreatingConversation() async throws {
    // Given a caller that goes away while the conversation row is written
    messageRepository.stub { $0.createConversation = { _ in throw CancellationError() } }

    // When
    let result = await open()

    // Then the cancellation reaches the caller instead of becoming an ordinary failure
    #expect(result.appError?.kind == .messageError)
    #expect(result.appError?.cause is CancellationError)
    #expect(wire.sent.isEmpty)
  }

  // MARK: Wire limits (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle")

  @Test("should store the first message without U+0000")
  func stripsNulFromOpenText() async throws {
    // When the text carries U+0000, which the gateway drops a whole basic message for
    _ = await open(firstMessage: "There is\u{0} something\u{0} you should know.")

    // Then the queued row is already the text the organisation will read
    #expect(
      try await storedMessages().map(\.content) == [WhistleRepositoryImplFixture.firstMessage])
  }

  @Test("should store open text free of U+0000 exactly as written")
  func storesTextAsWritten() async throws {
    // Given text with every kind of character the gateway stores fine
    let text = "Line one\nline two\ttabbed \u{1} 🙂 é"

    // When
    _ = await open(firstMessage: text)

    // Then
    #expect(try await storedMessages().map { KotlinText.equals($0.content, text) } == [true])
  }

  @Test(
    "should refuse open text made of U+0000 and whitespace alone before anything is minted")
  func refusesNulOnlyText() async throws {
    // When stripping U+0000 would leave an empty text, which the gateway refuses as missing
    let result = await open(firstMessage: "\u{0} \u{0}")

    // Then the refusal comes before the directory, the DID, the conversation and the socket
    #expect(result.appError?.kind == .validationError)
    #expect(orgDirectory.calls.isEmpty)
    #expect(navia.calls.isEmpty)
    #expect(wire.retired.isEmpty)
    #expect(wire.sent.isEmpty)
    #expect(try capturedConversations().isEmpty)
  }

  @Test("should mint the open message id as a 36-character UUID v4")
  func mintsOpenIdAsUUID() async throws {
    // When
    _ = await open()

    // Then the id sits well inside the 1-128 printable ASCII characters every receiver accepts
    let id = try JSONObject(parsing: try capturedPackedEnvelope()).optString("id")
    #expect(id.utf16.count == 36)
    #expect(try WhistleRepositoryImplFixture.isUUIDv4(id))
  }

  @Test("should mint the close message id as a 36-character UUID v4")
  func mintsCloseIdAsUUID() async throws {
    // Given
    try await givenActiveThread()

    // When
    _ = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then
    let id = try JSONObject(parsing: try capturedPackedEnvelope()).optString("id")
    #expect(id.utf16.count == 36)
    #expect(try WhistleRepositoryImplFixture.isUUIDv4(id))
  }
}
