import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ConnectWebSocketUseCase`: a connect that throws becomes a network error result carrying the
/// error's message, logged by its type, and a cancelled caller gets its cancellation back rather
/// than an error. Ported from nyx-android's `ConnectWebSocketUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ConnectWebSocketUseCaseTests {
  private let webSocketRepository = FakeWebSocketRepository()
  private let sink = RecordingLogSink()

  private var connectWebSocketUseCase: ConnectWebSocketUseCase {
    ConnectWebSocketUseCase(webSocketRepository: webSocketRepository, log: sink.log(.websocket))
  }

  @Test("a successful connect returns a value and calls the repository once")
  func successfulConnection() async throws {
    let result = try await connectWebSocketUseCase()

    #expect(result.value != nil)
    #expect(webSocketRepository.calls == [.connect])
  }

  @Test(
    "a connect that throws is a network error result carrying the message",
    arguments: [
      "Network unreachable", "Connection refused", "Connection timeout", "Authentication failed",
      "Certificate pinning failed", "Port 8443 is blocked by firewall",
    ])
  func connectFailure(message: String) async throws {
    try await expectNetworkError(thrown: message)
    #expect(webSocketRepository.calls == [.connect])
  }

  @Test("null error message gets helpful fallback")
  func messagelessFailure() async throws {
    // Given - An error without a message
    webSocketRepository.stub { $0.connect = { throw MessagelessFailure() } }

    // When - Attempting to connect
    let result = try await connectWebSocketUseCase()

    // Then - Should provide the fallback message, as Kotlin prints a null message
    guard case .error(let error) = result else {
      Issue.record("Should handle null message")
      return
    }
    #expect(error.kind == .networkError, "Should be network error")
    #expect(error.message == "Failed to connect: null")
  }

  @Test("connecting twice succeeds twice and calls the repository for each")
  func idempotent() async throws {
    let first = try await connectWebSocketUseCase()
    let second = try await connectWebSocketUseCase()

    #expect(first.value != nil && second.value != nil)
    #expect(webSocketRepository.calls == [.connect, .connect])
  }

  @Test("rethrows cancellation instead of returning an error")
  func rethrowsCancellation() async {
    // Given - the caller's task is cancelled while the connect is in flight
    webSocketRepository.stub { $0.connect = { throw CancellationError() } }

    // Then - the cancellation reaches the caller instead of turning into an error result
    await #expect(throws: CancellationError.self) { try await connectWebSocketUseCase() }
    #expect(sink.messages(at: .error).isEmpty)
  }

  // MARK: Not on Android

  @Test("should log a failed connect by its type only")
  func logsTheTypeOnly() async throws {
    webSocketRepository.stub {
      $0.connect = { throw TestFailure("wss://mediator.example.org did:peer:2.Ez6LS leaked") }
    }

    _ = try await connectWebSocketUseCase()

    #expect(sink.messages(at: .error) == ["Failed to connect to WebSocket: TestFailure"])
    #expect(sink.messages(at: .debug) == ["Connecting to WebSocket"])
  }

  // MARK: - Fixtures

  /// A connect that throws `message` is a network error result that carries it.
  private func expectNetworkError(
    thrown message: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    webSocketRepository.stub { $0.connect = { throw TestFailure(message) } }

    let result = try await connectWebSocketUseCase()

    guard case .error(let error) = result else {
      Issue.record("Should fail with network error", sourceLocation: sourceLocation)
      return
    }
    #expect(error.kind == .networkError, "Should be network error", sourceLocation: sourceLocation)
    #expect(error.message == "Failed to connect: \(message)", sourceLocation: sourceLocation)
  }
}
