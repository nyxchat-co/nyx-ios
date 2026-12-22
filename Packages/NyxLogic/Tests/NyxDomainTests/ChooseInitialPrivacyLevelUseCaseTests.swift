import NyxLogicTestSupport
import Testing

@testable import NyxDomain

@Suite(.timeLimit(.minutes(1)))
struct ChooseInitialPrivacyLevelUseCaseTests {
  private let registration = FakePushRegistrationRepository()

  @Test("a first choice is stored whatever the level, and only a level with push registers one")
  func firstChoice() async {
    let table: [(PrivacyLevel, push: Bool)] = [
      (.standard, true), (.tor, true), (.maximum, false),
    ]
    for (level, push) in table {
      let routes = FakeMediatorRouteRepository(chosen: false)
      let registration = FakePushRegistrationRepository()
      let useCase = ChooseInitialPrivacyLevelUseCase(routes: routes, push: registration)

      #expect(routes.privacyLevel == .maximum)
      #expect(await useCase(level))

      #expect(routes.isLevelChosen)
      #expect(routes.privacyLevel == level)
      #expect(registration.calls == (push ? [.pushAllowanceChanged(true)] : []), "\(level)")
    }
  }

  @Test("a choice that cannot be stored leaves the account unchosen")
  func failedWrite() async {
    let routes = FakeMediatorRouteRepository(chosen: false)
    routes.firstChoiceFails(true)

    let useCase = ChooseInitialPrivacyLevelUseCase(routes: routes, push: registration)

    #expect(await useCase(.standard) == false)

    #expect(!routes.isLevelChosen)
    #expect(registration.calls.isEmpty)
  }

  @Test("setup takes Maximum when nothing was chosen and keeps a choice that was")
  func ensureChosen() {
    let unchosen = FakeMediatorRouteRepository(chosen: false)
    #expect(ChooseInitialPrivacyLevelUseCase(routes: unchosen, push: registration).ensureChosen())
    #expect(unchosen.isLevelChosen && unchosen.privacyLevel == .maximum)

    let chosen = FakeMediatorRouteRepository(level: .standard)
    #expect(ChooseInitialPrivacyLevelUseCase(routes: chosen, push: registration).ensureChosen())
    #expect(chosen.privacyLevel == .standard)

    let broken = FakeMediatorRouteRepository(chosen: false)
    broken.firstChoiceFails(true)
    #expect(!ChooseInitialPrivacyLevelUseCase(routes: broken, push: registration).ensureChosen())
  }
}
