import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `AcceptInvitationUseCase`: nyx-android's `AcceptInvitationUseCaseTest`, its input checks, the
/// typed results it hands the UI, and the features request a committed accept makes.
struct AcceptInvitationUseCaseTests {
  private static let request = AcceptInvitationRequest(
    inviteId: "invite-123", senderDid: "did:example:123456", senderName: "Test User",
    receiverDid: "did:example:receiver")

  private let inviteRepository = FakeInviteRepository()

  private var useCase: AcceptInvitationUseCase {
    AcceptInvitationUseCase(
      inviteRepository: inviteRepository)
  }

  private func request(inviteId: String = "invite-123", senderDid: String = "did:example:123456")
    -> AcceptInvitationRequest
  {
    AcceptInvitationRequest(
      inviteId: inviteId, senderDid: senderDid, senderName: "Test User",
      receiverDid: "did:example:receiver")
  }

  private func givenAccept(_ answer: @escaping @Sendable () throws -> AcceptInvitationResult) {
    inviteRepository.stub { stubs in stubs.acceptInvitation = { _ in try answer() } }
  }

  @Test("successful invitation acceptance returns success result")
  func success() async throws {
    givenAccept { .success(conversationId: "connection-456") }

    let result = try await useCase(request())

    #expect(result == .success(conversationId: "connection-456"))
  }

  @Test("an empty or blank invite ID returns failure", arguments: ["", "   "])
  func emptyInviteId(inviteId: String) async throws {
    let result = try await useCase(request(inviteId: inviteId))

    #expect(result == .error(message: "Invite ID cannot be empty"))
  }

  @Test("an empty or blank sender DID returns failure", arguments: ["", "   "])
  func emptySenderDid(senderDid: String) async throws {
    let result = try await useCase(request(senderDid: senderDid))

    #expect(result == .error(message: "Sender DID cannot be empty"))
  }

  @Test("repository failure propagates correctly")
  func repositoryFailure() async throws {
    givenAccept { .failed(message: "Network error") }

    let result = try await useCase(request())

    #expect(result == .error(message: "Network error"))
  }

  @Test("a repository that needs a connection says so rather than failing")
  func needsConnection() async throws {
    givenAccept { .needsConnection }

    #expect(try await useCase(request()) == .needsConnection)
  }

  @Test("valid request parameters succeed")
  func validRequest() async throws {
    givenAccept { .success(conversationId: "connection-789") }

    let result = try await useCase(
      request(inviteId: "invite-valid-id", senderDid: "did:example:validuser"))

    #expect(result == .success(conversationId: "connection-789"))
  }

  @Test("repository rejection surfaces the reason rather than a message")
  func rejection() async throws {
    givenAccept { .rejected(reason: .expired) }

    let result = try await useCase(request())

    // The UI needs the reason to pick a localized string.
    #expect(result == .rejected(reason: .expired))
  }

  @Test("each rejection reason is preserved end to end")
  func everyRejectionReason() async throws {
    for reason in InvitationRejectionReason.allCases {
      givenAccept { .rejected(reason: reason) }

      let result = try await useCase(request())

      #expect(result == .rejected(reason: reason), "Should be rejected for \(reason)")
    }
  }

  // MARK: - Features (docs/protocols/attachments.md, "Capabilities: `features`")

  // MARK: - Cancellation

  @Test("should rethrow a cancellation of the accept instead of reporting it")
  func cancelledAccept() async throws {
    givenAccept { throw CancellationError() }

    await #expect(throws: CancellationError.self) { _ = try await useCase(Self.request) }
  }

  @Test("should carry the message of an accept that throws")
  func throwingAccept() async throws {
    givenAccept { throw TestFailure("database is locked") }

    let result = try await useCase(Self.request)

    #expect(result == .error(message: "database is locked"))
  }
}
