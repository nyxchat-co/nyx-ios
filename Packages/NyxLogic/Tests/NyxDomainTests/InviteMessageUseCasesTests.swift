import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `SendInviteMessageUseCase`: nyx-android's `SendInviteMessageUseCaseTest`, its input checks, a
/// failed send reported as a failed `Result`, and the caller's cancellation propagated instead.
///
/// The repository answers a `Result` and does not throw on iOS, so a cancelled send is one that
/// fails with `CancellationError`, which the use case throws; Android's mock throws
/// `CancellationException`, and a send that throws is one that fails.
struct SendInviteMessageUseCaseTests {
  private static let myDid = "did:peer:2.EzMyPairwiseDid"
  private static let contactDid = "did:peer:2.EzContactDid"
  private static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let keys = FakeNaviaRepository.testBundle.inviteKeys()

  private let inviteRepository = FakeInviteRepository()

  private var useCase: SendInviteMessageUseCase {
    SendInviteMessageUseCase(inviteRepository: inviteRepository)
  }

  private func givenSent(_ answer: Result<String, any Error>) {
    inviteRepository.stub { stubs in stubs.sendInviteMessage = { _, _, _, _, _ in answer } }
  }

  @Test("should rethrow the caller's cancellation instead of reporting a failure")
  func rethrowsCancellation() async {
    // The scan screen closes while the INVITE is being sent.
    givenSent(.failure(CancellationError()))

    // The caller stops rather than carrying on with a failed result.
    await #expect(throws: CancellationError.self) {
      _ = try await useCase(
        myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce, contactName: "Sara",
        keys: Self.keys)
    }
  }

  @Test("should report a send that throws as a failed result")
  func failedSend() async throws {
    givenSent(.failure(TestFailure("socket closed")))

    let result = try await useCase(
      myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce, contactName: "Sara",
      keys: Self.keys)

    guard case .failure(let error) = result else {
      Issue.record("Expected a failure but was \(result)")
      return
    }
    #expect(throwableMessage(error) == "socket closed")
  }

  @Test("should pass the repository's result through")
  func passesResultThrough() async throws {
    inviteRepository.stub { stubs in
      stubs.sendInviteMessage = { myDid, contactDid, nonce, contactName, keys in
        myDid == Self.myDid && contactDid == Self.contactDid && nonce == Self.nonce
          && contactName == "Sara" && keys == Self.keys
          ? .success("sent") : .failure(TestFailure("wrong arguments"))
      }
    }

    let result = try await useCase(
      myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce, contactName: "Sara",
      keys: Self.keys)

    #expect(try result.get() == "sent")
  }

  private final class WaitingChats: NewContactRings {
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())

    var dids: [String] { recorded.withLock { $0 } }

    func contactActive(conversationId: String) async {}
    func contactWaiting(ownDid: String) async { recorded.withLock { $0.append(ownDid) } }
  }

  @Test(
    "a chat whose invite left, or may have, is told as waiting",
    arguments: [(0, true), (1, true), (2, false)])
  func tellsAWaitingChat(outcome: Int, told: Bool) async throws {
    let answers: [Result<String, any Error>] = [
      .success("sent"), .failure(SendUnconfirmedError(reason: "timed out")),
      .failure(TestFailure("socket closed")),
    ]
    givenSent(answers[outcome])
    let chats = WaitingChats()

    _ = try await SendInviteMessageUseCase(
      inviteRepository: inviteRepository, newContactRings: chats)(
        myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce, contactName: "Sara",
        keys: Self.keys)

    #expect(chats.dids == (told ? [Self.myDid] : []))
  }

  @Test("should fail without sending when the name is blank or too long")
  func rejectsName() async throws {
    let blank = try await useCase(
      myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce, contactName: " ",
      keys: Self.keys)
    let tooLong = try await useCase(
      myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce,
      contactName: String(repeating: "N", count: 51), keys: Self.keys)

    #expect(throws: (any Error).self) { try blank.get() }
    #expect(throws: (any Error).self) { try tooLong.get() }
    #expect(inviteRepository.calls.isEmpty)
  }

  @Test("should send a name of exactly 50 characters")
  func acceptsNameAtTheLimit() async throws {
    givenSent(.success("sent"))

    let result = try await useCase(
      myDid: Self.myDid, contactDid: Self.contactDid, nonce: Self.nonce,
      contactName: String(repeating: "N", count: 50), keys: Self.keys)

    #expect(try result.get() == "sent")
  }
}

/// `SendAuthMessageUseCase`, which nyx-android does not test: its input checks and the caller's
/// cancellation, as `SendInviteMessageUseCaseTests` pins them for the INVITE.
struct SendAuthMessageUseCaseTests {
  private let inviteRepository = FakeInviteRepository()

  private var useCase: SendAuthMessageUseCase {
    SendAuthMessageUseCase(inviteRepository: inviteRepository)
  }

  @Test("should fail without sending when a DID is blank")
  func rejectsBlankDids() async throws {
    let noMine = try await useCase(myDid: " ", contactDid: "did:peer:2.EzContactDid")
    let noTheirs = try await useCase(myDid: "did:peer:2.EzMyPairwiseDid", contactDid: "")

    guard case .failure(let mine) = noMine, case .failure(let theirs) = noTheirs else {
      Issue.record("Expected failures but were \(noMine) and \(noTheirs)")
      return
    }
    #expect(throwableMessage(mine) == "My DID cannot be empty")
    #expect(throwableMessage(theirs) == "Contact DID cannot be empty")
    #expect(inviteRepository.calls.isEmpty)
  }

  @Test("should rethrow the caller's cancellation instead of reporting a failure")
  func rethrowsCancellation() async {
    inviteRepository.stub { stubs in
      stubs.sendAuthMessage = { _, _ in .failure(CancellationError()) }
    }

    await #expect(throws: CancellationError.self) {
      _ = try await useCase(myDid: "did:peer:2.EzMyPairwiseDid", contactDid: "did:peer:2.EzContact")
    }
  }
}

/// `GeneratePairwiseDidUseCase`: nyx-android's `GeneratePairwiseDidUseCaseTest`. Navia generates
/// the DID with exactly the endpoint and routing keys given, and its result comes back untouched.
struct GeneratePairwiseDidUseCaseTests {
  private static let endpoint = "https://mediator.example.org"
  private static let routingKeys = ["did:peer:2.EzMediator"]

  private let naviaRepository = FakeNaviaRepository()

  private var useCase: GeneratePairwiseDidUseCase {
    GeneratePairwiseDidUseCase(naviaRepository: naviaRepository)
  }

  @Test("returns the DID Navia generated for the mediator routing")
  func generatedDid() async {
    naviaRepository.stub { stubs in
      stubs.generateDID = { endpoint, routingKeys in
        endpoint == Self.endpoint && routingKeys == Self.routingKeys
          ? .success("did:peer:2.EzPairwise") : .error(.cryptoError(message: "wrong arguments"))
      }
    }

    let result = await useCase(serviceEndpoint: Self.endpoint, routingKeys: Self.routingKeys)

    #expect(result.value == "did:peer:2.EzPairwise")
    #expect(
      naviaRepository.calls == [
        .generateDID(serviceEndpoint: Self.endpoint, routingKeys: Self.routingKeys)
      ])
  }

  @Test("returns the error Navia reported")
  func naviaError() async {
    naviaRepository.stub { stubs in
      stubs.generateDID = { _, _ in .error(.cryptoError(message: "navia unavailable")) }
    }

    let result = await useCase(serviceEndpoint: Self.endpoint, routingKeys: Self.routingKeys)

    guard case .error(let error) = result else {
      Issue.record("Expected the error but was \(result)")
      return
    }
    #expect(error.kind == .cryptoError)
    #expect(error.message == "navia unavailable")
  }
}

/// `GetMediatorServiceEndpointUseCase`: nyx-android's `GetMediatorServiceEndpointUseCaseTest`. It
/// returns exactly what `MediatorEndpointRepository` holds.
struct GetMediatorServiceEndpointUseCaseTests {
  private let repository = FakeMediatorEndpointRepository()

  private var useCase: GetMediatorServiceEndpointUseCase {
    GetMediatorServiceEndpointUseCase(mediatorEndpointRepository: repository)
  }

  @Test("returns the mediator service endpoint")
  func endpoint() {
    repository.endpoint = "https://mediator.example.org"

    #expect(useCase() == "https://mediator.example.org")
  }

  @Test("returns nil when no mediator is configured")
  func noEndpoint() {
    repository.endpoint = nil

    #expect(useCase() == nil)
  }
}
