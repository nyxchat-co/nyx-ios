import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `DisconnectWebSocketUseCase`: a failed disconnect becomes an error result logged by its type,
/// and a cancelled caller gets its cancellation back rather than an error. Ported from
/// nyx-android's `DisconnectWebSocketUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct DisconnectWebSocketUseCaseTests {
  private let webSocketRepository = FakeWebSocketRepository()
  private let receipts = RecordingDeliveredReceiptQueue()
  private let sink = RecordingLogSink()

  private var disconnectWebSocket: DisconnectWebSocketUseCase {
    DisconnectWebSocketUseCase(
      webSocketRepository: webSocketRepository, receipts: receipts, log: sink.log(.websocket))
  }

  @Test("returns Success when the repository disconnects")
  func success() async throws {
    let result = try await disconnectWebSocket()

    #expect(result.value != nil)
    #expect(webSocketRepository.calls == [.disconnect])
  }

  @Test("maps a failure to an error result")
  func failureIsAnErrorResult() async throws {
    webSocketRepository.stub { $0.disconnect = { throw TestFailure("socket gone") } }

    let result = try await disconnectWebSocket()

    guard case .error(let error) = result else {
      Issue.record("A failed disconnect is an error result")
      return
    }
    #expect(error.kind == .generalError, "The error is a general error")
    #expect(error.message == "Failed to disconnect: socket gone")
  }

  @Test("rethrows cancellation instead of returning an error")
  func rethrowsCancellation() async {
    // Given - the caller's task is cancelled while the disconnect is in flight
    webSocketRepository.stub { $0.disconnect = { throw CancellationError() } }

    // Then - the cancellation reaches the caller instead of turning into an error result
    await #expect(throws: CancellationError.self) { try await disconnectWebSocket() }
    #expect(sink.messages(at: .error).isEmpty)
  }

  @Test("sends the receipts owed before it takes the socket down")
  func flushesBeforeDisconnecting() async throws {
    // Given
    let timeline = Timeline()
    receipts.onFlush { timeline.record("flush") }
    webSocketRepository.stub { $0.disconnect = { timeline.record("disconnect") } }

    // When
    _ = try await disconnectWebSocket()

    // Then the queue is flushed while the socket is still up
    #expect(timeline.events == ["flush", "disconnect"])
  }

  @Test("does not disconnect when the caller is cancelled during the flush")
  func cancelledDuringTheFlush() async {
    // Given
    receipts.onFlush { throw CancellationError() }

    // Then the cancellation reaches the caller, and the socket is left alone
    await #expect(throws: CancellationError.self) { try await disconnectWebSocket() }
    #expect(webSocketRepository.calls.isEmpty)
  }

  // MARK: Not on Android

  @Test("should log a failed disconnect by its type only")
  func logsTheTypeOnly() async throws {
    webSocketRepository.stub { $0.disconnect = { throw TestFailure("did:peer:2.Ez6LS leaked") } }

    _ = try await disconnectWebSocket()

    #expect(sink.messages(at: .error) == ["Failed to disconnect from WebSocket: TestFailure"])
  }

  @Test("should hand the wait for the inbound handlers to the repository")
  func awaitsInboundIdle() async throws {
    try await disconnectWebSocket.awaitInboundIdle()

    #expect(webSocketRepository.calls == [.awaitInboundIdle])
  }
}
