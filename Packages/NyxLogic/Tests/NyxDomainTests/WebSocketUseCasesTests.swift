import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetServerDidUseCase` returns exactly what `MediatorDidRepository` holds: ported from
/// nyx-android's `GetServerDidUseCaseTest`.
struct GetServerDidUseCaseTests {
  private let mediatorDidRepository = FakeMediatorDidRepository()

  private var useCase: GetServerDidUseCase {
    GetServerDidUseCase(mediatorDidRepository: mediatorDidRepository)
  }

  @Test("returns the stored mediator DID")
  func returnsTheStoredDid() async throws {
    mediatorDidRepository.did = "did:peer:2.own"

    let result = try await useCase()

    #expect(result == "did:peer:2.own")
    #expect(mediatorDidRepository.reads == 1)
  }

  @Test("returns null before a mediator DID exists")
  func returnsNilBeforeADidExists() async throws {
    mediatorDidRepository.did = nil

    #expect(try await useCase() == nil)
  }
}

/// `ObserveWebSocketConnectionUseCase` streams the repository's connection state, the current value
/// first. nyx-android has no test of it.
@Suite(.timeLimit(.minutes(1)))
struct ObserveWebSocketConnectionUseCaseTests {
  private let webSocketRepository = FakeWebSocketRepository(connected: false)

  @Test("should stream the connection state, the current value first")
  func streamsTheConnectionState() async {
    let useCase = ObserveWebSocketConnectionUseCase(webSocketRepository: webSocketRepository)
    var states = useCase().makeAsyncIterator()

    #expect(await states.next() == false)
    webSocketRepository.connected = true
    #expect(await states.next() == true)
  }
}
