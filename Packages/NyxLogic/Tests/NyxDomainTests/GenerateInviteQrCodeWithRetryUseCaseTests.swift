import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GenerateInviteQrCodeWithRetryUseCase`: nyx-android's `GenerateInviteQrCodeWithRetryUseCaseTest`,
/// the retry count, the linear backoff on virtual time, and the error type carried out of the
/// last failed attempt, never its text.
///
/// The waits go through a `VirtualTime` that moves itself, as `runTest` skips a `delay`, so
/// `time.now` is Android's `currentTime`. Android's test of a successful link that is null is not
/// ported: `AppResult<String>` has no null success.
@Suite(.timeLimit(.minutes(1)))
struct GenerateInviteQrCodeWithRetryUseCaseTests {
  private static let contact = "Alice"
  private static let link = "https://nyxchat.co/invite#payload"
  private static let qrSizePx = 1_600

  private let inviteRepository = FakeInviteRepository()
  private let qrCodeRenderer = FakeQrCodeRenderer()
  private let time = VirtualTime(autoAdvance: true)
  private let socket = FakeWebSocketRepository(connected: true)

  private var requireConnection: RequireConnectionUseCase {
    RequireConnectionUseCase(webSocketRepository: socket)
  }

  private var useCase: GenerateInviteQrCodeWithRetryUseCase {
    let time = time
    return GenerateInviteQrCodeWithRetryUseCase(
      inviteRepository: inviteRepository,
      qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection,
      sleep: { try await time.sleep(for: $0) },
      log: NyxLog(.contacts, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  private func givenLinks(_ first: AppResult<String>, _ rest: AppResult<String>...) {
    let replies = Replies(first, then: rest)
    inviteRepository.stub { stubs in
      stubs.generateInviteLink = { contactName in
        contactName == Self.contact ? replies.next() : .error(.generalError(message: "wrong name"))
      }
    }
  }

  private var linkRequests: Int {
    inviteRepository.calls.filter { $0 == .generateInviteLink(contactName: Self.contact) }.count
  }

  @Test("a linked device whose main device keeps the code to itself says so, and makes none")
  func mainKeepsTheCode() async throws {
    let linked = GenerateInviteQrCodeWithRetryUseCase(
      inviteRepository: inviteRepository, qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection, relay: MainKeepsTheCode())

    let result = try await linked(contactName: Self.contact)

    guard case .mainOnly = result else {
      Issue.record("Expected mainOnly but was \(result)")
      return
    }
    #expect(inviteRepository.calls.isEmpty)
  }

  @Test("link and render succeed on the first attempt")
  func firstAttempt() async throws {
    givenLinks(.success(Self.link))

    let result = try await useCase(contactName: Self.contact)

    guard case .success(let qrCode, let qrData) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(qrCode === FakeQrCodeRenderer.image)
    #expect(qrData == Self.link)
    #expect(qrCodeRenderer.calls == [.init(content: Self.link, sizePixels: Self.qrSizePx)])
    #expect(linkRequests == 1)
    #expect(time.now == .zero)
  }

  @Test("link fails twice then succeeds on the third attempt after linear backoff")
  func linearBackoff() async throws {
    givenLinks(
      .error(.generalError(message: "offline")), .error(.generalError(message: "offline")),
      .success(Self.link))

    let result = try await useCase(contactName: Self.contact)

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(linkRequests == 3)
    // 1 000 ms after attempt 1, 2 000 ms after attempt 2.
    #expect(time.now == .milliseconds(3_000))
  }

  @Test("render failing on every attempt returns Error naming the render failure's type")
  func renderFails() async throws {
    givenLinks(.success(Self.link))
    qrCodeRenderer.stub { stubs in
      stubs.render = { _, _ in throw TestFailure("encode failed for \(Self.link)") }
    }

    let result = try await useCase(contactName: Self.contact)

    guard case .error(let errorType, let attemptsUsed) = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(errorType == "TestFailure")
    #expect(attemptsUsed == 3)
    #expect(
      qrCodeRenderer.calls
        == Array(repeating: .init(content: Self.link, sizePixels: Self.qrSizePx), count: 3))
    // The last attempt returns without a trailing delay.
    #expect(time.now == .milliseconds(3_000))
  }

  @Test("link failure on every attempt honours a custom maxRetries and skips rendering")
  func customMaxRetries() async throws {
    givenLinks(.error(.generalError(message: "mediator down for did:peer:2.EzOurs")))

    let result = try await useCase(contactName: Self.contact, maxRetries: 2)

    guard case .error(let errorType, let attemptsUsed) = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(errorType == "GeneralError")
    #expect(attemptsUsed == 2)
    #expect(linkRequests == 2)
    #expect(qrCodeRenderer.calls.isEmpty)
  }

  private static func keyFailure(permanent: Bool) -> AppResult<String> {
    .error(.generalError(message: "key", cause: InviteKeyUnavailableError(permanent: permanent)))
  }

  @Test("a key the mediator did not store stops the attempts, permanent or not")
  func keyRefused() async throws {
    for permanent in [true, false] {
      givenLinks(Self.keyFailure(permanent: permanent), .success(Self.link))

      let result = try await useCase(contactName: Self.contact)

      guard case .error(let errorType, let attemptsUsed) = result else {
        Issue.record("Expected an error but was \(result)")
        return
      }
      #expect(errorType == "GeneralError")
      #expect(attemptsUsed == 1)
    }
  }

  @Test("no log line carries the contact's name or a failure's text")
  func noLogLineCarriesNameOrFailureText() async throws {
    givenLinks(
      .error(.generalError(message: "mediator down for did:peer:2.EzOurs")),
      .success(Self.link))
    qrCodeRenderer.stub { stubs in
      stubs.render = { _, _ in throw TestFailure("encode failed for \(Self.link)") }
    }
    let sink = RecordingLogSink()
    let useCase = GenerateInviteQrCodeWithRetryUseCase(
      inviteRepository: inviteRepository,
      qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection,
      sleep: { try await time.sleep(for: $0) },
      log: NyxLog(.contacts, sink: sink, debugLevelsEnabled: true))

    _ = try await useCase(contactName: Self.contact, maxRetries: 2)

    let lines = sink.messages(at: .debug) + sink.messages(at: .error)
    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { !$0.contains(Self.contact) }, "a name in \(lines)")
    #expect(
      lines.allSatisfy {
        !$0.contains("did:") && !$0.contains("encode failed") && !$0.contains("mediator down")
      }, "a failure's text in \(lines)")
    #expect(lines.contains { $0.hasSuffix("GeneralError") }, "no link failure's type in \(lines)")
    #expect(lines.contains { $0.hasSuffix("TestFailure") }, "no render failure's type in \(lines)")
  }

  @Test("a result describes itself with fixed text, since the QR data carries our DID and name")
  func resultDescriptionIsFixed() async throws {
    givenLinks(.success("did:peer:2.EzOurs Alice"))

    let success = try await useCase(contactName: Self.contact)
    let failure = GenerateInviteQrCodeWithRetryUseCase.Result.error(
      errorType: "GeneralError", attemptsUsed: 3)

    for text in ["\(success)", String(describing: success), String(reflecting: success)] {
      #expect(text == "Success")
    }
    #expect("\(failure)" == "Error(errorType: GeneralError, attemptsUsed: 3)")
  }

  @Test("should answer needs-a-connection at once, spending no retry, when the socket is down")
  func needsConnection() async throws {
    givenLinks(.success(Self.link))
    socket.stub { $0.awaitConnected = { _ in false } }

    let result = try await useCase(contactName: Self.contact)

    guard case .needsConnection = result else {
      Issue.record("Expected needsConnection but was \(result)")
      return
    }
    #expect(linkRequests == 0)
    #expect(qrCodeRenderer.calls.isEmpty)
    #expect(time.now == .zero)
  }

  @Test("should rethrow a cancellation during the wait between attempts")
  func cancelledWait() async throws {
    // The QR screen closes while the use case waits to try again.
    givenLinks(.error(.generalError(message: "offline")))
    let time = VirtualTime()
    let useCase = GenerateInviteQrCodeWithRetryUseCase(
      inviteRepository: inviteRepository,
      qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection,
      sleep: { try await time.sleep(for: $0) },
      log: NyxLog(.contacts, sink: RecordingLogSink(), debugLevelsEnabled: true))
    let generating = Task { try await useCase(contactName: Self.contact) }
    #expect(await waitUntil { time.sleeperCount == 1 })

    generating.cancel()

    await #expect(throws: CancellationError.self) { _ = try await generating.value }
    #expect(linkRequests == 1)
  }

  @Test("should rethrow a link request the repository answers as cancelled, without a retry")
  func cancelledLink() async throws {
    // The repository carries a cancellation inside its error, where Android's throws it.
    givenLinks(
      .error(.generalError(message: "Failed to generate DID: null", cause: CancellationError())),
      .success(Self.link))
    let sink = RecordingLogSink()
    let useCase = GenerateInviteQrCodeWithRetryUseCase(
      inviteRepository: inviteRepository,
      qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection,
      sleep: { try await time.sleep(for: $0) },
      log: NyxLog(.contacts, sink: sink, debugLevelsEnabled: true))

    await #expect(throws: CancellationError.self) {
      _ = try await useCase(contactName: Self.contact)
    }
    #expect(linkRequests == 1)
    #expect(qrCodeRenderer.calls.isEmpty)
    #expect(time.now == .zero)
    #expect(sink.messages == ["Attempt 1 of 3 to generate the QR code"])
  }
}

private struct MainKeepsTheCode: CodeRelay {
  func isLinked() async -> Bool { true }
  func take(words: String) async -> CodeRelayAnswer { .mainOnly }
  func showCode() async -> CodeRelayShown { .mainOnly }
}
