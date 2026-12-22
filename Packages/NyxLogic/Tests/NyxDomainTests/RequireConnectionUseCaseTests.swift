import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `RequireConnectionUseCase`: nyx-android's `RequireConnectionUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct RequireConnectionUseCaseTests {
  private let socket = FakeWebSocketRepository(connected: true)

  private var useCase: RequireConnectionUseCase {
    RequireConnectionUseCase(webSocketRepository: socket)
  }

  @Test("should pass when the socket is authenticated, after asking for the grace only")
  func passes() async throws {
    #expect(try await useCase())
    #expect(
      socket.calls == [
        .awaitConnected(
          timeoutMs: AppConstants.WebSocket.networkActionGrace.wholeMilliseconds)
      ])
  }

  @Test("should wait only the grace for a socket that stays down, not the send wait")
  func shorterThanSendWait() async throws {
    socket.connected = false

    #expect(try await !useCase())
    #expect(AppConstants.WebSocket.networkActionGrace < AppConstants.WebSocket.sendWaitForAuth)
  }
}
