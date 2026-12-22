import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The Tor use cases and the bridge choice they carry. The port of nyx-android's `TorUseCasesTest`.
@Suite(.timeLimit(.minutes(1)))
struct TorUseCasesTests {
  private let repository = FakeTorRepository()
  private let saved = TorBridgeConfig(webtunnelLines: "webtunnel 192.0.2.1:443 AAAA")

  @Test("apply hands the choice to the repository and starts nothing")
  func applyHandsTheChoiceOver() async throws {
    try await ApplyTorBridgesUseCase(repository: repository)(saved)

    #expect(repository.calls == [.applyBridges(saved)])
  }

  @Test("a choice that is refused is the repository's own error")
  func refusedChoice() async {
    repository.stub { $0.applyBridges = { _ in throw InvalidTorBridgesError() } }

    await #expect(throws: InvalidTorBridgesError()) {
      try await ApplyTorBridgesUseCase(repository: repository)(
        TorBridgeConfig(webtunnelLines: "bad line"))
    }
  }

  @Test("start, release and reset go to the repository, and the saved choice is read from it")
  func callsGoToTheRepository() async throws {
    let config = saved
    repository.stub { $0.bridges = { config } }

    try await StartTorUseCase(repository: repository)()
    await ReleaseTorUseCase(repository: repository)()
    await ResetTorUseCase(repository: repository)()

    #expect(repository.calls == [.start, .release, .reset])
    #expect(try GetTorBridgesUseCase(repository: repository)() == saved)
  }

  @Test("the state follows the repository, from where it stands")
  func stateFollowsTheRepository() async {
    repository.set(.connecting(percent: 40))
    var states = ObserveTorStateUseCase(repository: repository)().makeAsyncIterator()

    #expect(await states.next() == .connecting(percent: 40))
    repository.set(.connected)
    #expect(await states.next() == .connected)
  }

  @Test("the route follows the repository, from where it stands")
  func routeFollowsTheRepository() async {
    var routes = ObserveTorRouteUseCase(repository: repository)().makeAsyncIterator()

    #expect(await routes.next() == TorRouteState())
    repository.set(route: TorRouteState(via: .snowflake))
    #expect(await routes.next() == TorRouteState(via: .snowflake))
  }

  @Test("a bridge choice prints a count of lines, never a line")
  func choicePrintsNoLine() {
    let config = TorBridgeConfig(
      webtunnelLines: "webtunnel 192.0.2.1:443 AAAA\n\n  \nBridge webtunnel x")

    var dumped = ""
    dump(config, to: &dumped)

    #expect(String(describing: config) == "TorBridgeConfig(lines=2)")
    #expect(!String(reflecting: config).contains("192.0.2.1"))
    #expect(!dumped.contains("192.0.2.1"))
  }
}
