import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `OpenWhistleUseCase`: what reaches the repository, and what is refused before it. nyx-android's
/// `OpenWhistleUseCaseTest`.
///
/// U+0000 never counts as text (`docs/protocols/whistles.md`, "Messages, receipts and the
/// ratchet"). The repository strips it again before packing; these tests pin that the use case
/// already measures and hands over the text without it, so a draft of nothing but U+0000 is refused
/// here rather than one layer down.
@Suite(.timeLimit(.minutes(1)))
struct OpenWhistleUseCaseTests {
  private static let orgId = "org_demo_news"
  private static let openerDid = "did:peer:opener"
  private static let conversationId = "conv-1"

  private let whistleRepository = FakeWhistleRepository()
  private let useCase: OpenWhistleUseCase

  init() {
    useCase = OpenWhistleUseCase(whistleRepository: whistleRepository)
  }

  @Test(
    "should refuse text made only of U+0000, or of U+0000 and whitespace, before reaching the repository",
    arguments: ["\u{0}\u{0}", "\u{0} \n\t\u{0}"])
  func emptyText(firstMessage: String) async {
    let result = await useCase(
      orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: firstMessage)

    expectValidationError(result)
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test("should hand the repository the text without U+0000 and trimmed")
  func sendableText() async {
    // Given
    givenOpenSucceeds()

    // When
    let result = await useCase(
      orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: "\u{0} hi \u{0}")

    // Then
    expectSuccess(result)
    #expect(
      whistleRepository.calls == [
        .openWhistle(
          orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: "hi")
      ])
  }

  @Test("should measure the limit after removing U+0000")
  func limitAfterNul() async {
    // Given
    givenOpenSucceeds()
    let atLimit = String(repeating: "x", count: OpenWhistleUseCase.maxFirstMessageLength)

    // When
    let result = await useCase(
      orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: atLimit + "\u{0}\u{0}")

    // Then
    expectSuccess(result)
    #expect(
      whistleRepository.calls == [
        .openWhistle(
          orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: atLimit)
      ])
  }

  @Test("should refuse text over 16 000 characters")
  func overTheLimit() async {
    // When
    let result = await useCase(
      orgId: Self.orgId, expectedDid: Self.openerDid,
      firstMessage: String(repeating: "x", count: OpenWhistleUseCase.maxFirstMessageLength + 1))

    // Then
    expectValidationError(result)
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test("should hand back the network error of a socket that did not come back in time")
  func networkError() async {
    // Given a repository whose bounded wait for the socket ran out
    whistleRepository.stub { stubs in
      stubs.openWhistle = { _, _, _ in
        .error(.networkError(message: "WebSocket not connected"))
      }
    }

    // When
    let result = await useCase(
      orgId: Self.orgId, expectedDid: Self.openerDid, firstMessage: "hi")

    // Then unchanged, so the screen shows it as "No connection" rather than a generic failure
    guard case .error(let error) = result else {
      Issue.record("expected the network error, got \(result)")
      return
    }
    #expect(error.kind == .networkError)
    #expect(error.message == "WebSocket not connected")
  }

  // MARK: iOS additions

  @Test("should refuse a blank organisation id or DID")
  func blankIds() async {
    givenOpenSucceeds()

    let noOrg = await useCase(orgId: " ", expectedDid: Self.openerDid, firstMessage: "hi")
    let noDid = await useCase(orgId: Self.orgId, expectedDid: "\t", firstMessage: "hi")

    #expect(noOrg.failure?.message == "Organisation id is required")
    #expect(noDid.failure?.message == "Organisation DID is required")
    #expect(whistleRepository.calls.isEmpty)
  }

  // MARK: Fixtures

  private func givenOpenSucceeds() {
    whistleRepository.stub { $0.openWhistle = { _, _, _ in .success(Self.conversationId) } }
  }

  private func expectSuccess(
    _ result: AppResult<String>, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    guard case .success(let conversationId) = result else {
      Issue.record("expected the conversation id, got \(result)", sourceLocation: sourceLocation)
      return
    }
    #expect(conversationId == Self.conversationId, sourceLocation: sourceLocation)
  }

  private func expectValidationError(
    _ result: AppResult<String>, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    guard case .error(let error) = result else {
      Issue.record("expected a refusal, got \(result)", sourceLocation: sourceLocation)
      return
    }
    #expect(error.kind == .validationError, sourceLocation: sourceLocation)
  }
}
