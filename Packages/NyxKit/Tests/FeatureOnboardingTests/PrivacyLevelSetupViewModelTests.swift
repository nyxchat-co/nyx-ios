import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing
import ViewInspector

@testable import FeatureOnboarding

@MainActor
struct PrivacyLevelSetupViewModelTests {
  private let routes = FakeMediatorRouteRepository(chosen: false)
  private let flow = RestoreFlowStore()
  private let viewModel: PrivacyLevelSetupViewModel

  init() {
    viewModel = PrivacyLevelSetupViewModel(
      choose: ChooseInitialPrivacyLevelUseCase(
        routes: routes, push: FakePushRegistrationRepository()),
      flow: flow)
  }

  @Test("no level is selected and Continue is off until one is tapped")
  func nothingPreselected() {
    #expect(viewModel.selected == nil)
    #expect(!viewModel.canContinue)

    viewModel.select(.tor)

    #expect(viewModel.selected == .tor)
    #expect(viewModel.canContinue)
    #expect(!routes.isLevelChosen)
  }

  @Test(
    "the step leads on to the code for a joining device and to the appearance step otherwise",
    arguments: [
      (nil, PostPrivacyLevelRoute.appearanceSetup),
      (.fromFile, .appearanceSetup),
      (.fromTransfer, .appearanceSetup),
      (.linkDevice, .linkJoin),
    ] as [(RestoreMode?, PostPrivacyLevelRoute)])
  func nextRoute(mode: RestoreMode?, route: PostPrivacyLevelRoute) {
    if let mode { flow.choose(mode) }

    #expect(viewModel.nextRoute == route)
  }

  @Test("Continue stores the tapped level, each of the three")
  func continueStores() async {
    for level in PrivacyLevel.allCases {
      let routes = FakeMediatorRouteRepository(chosen: false)
      let viewModel = PrivacyLevelSetupViewModel(
        choose: ChooseInitialPrivacyLevelUseCase(
          routes: routes, push: FakePushRegistrationRepository()),
        flow: RestoreFlowStore())
      viewModel.select(level)

      #expect(await viewModel.confirm())

      #expect(routes.isLevelChosen && routes.privacyLevel == level, "\(level)")
    }
  }

  @Test("a failed write stays on the step and can be tried again")
  func failedWrite() async {
    routes.firstChoiceFails(true)
    viewModel.select(.standard)

    #expect(await viewModel.confirm() == false)
    #expect(viewModel.failed)
    #expect(!routes.isLevelChosen)

    routes.firstChoiceFails(false)
    #expect(await viewModel.confirm())
    #expect(!viewModel.failed)
  }

  @Test("a build with no onion address offers Standard alone")
  func withoutOnion() {
    let viewModel = PrivacyLevelSetupViewModel(
      choose: ChooseInitialPrivacyLevelUseCase(
        routes: FakeMediatorRouteRepository(isAvailable: false, chosen: false),
        push: FakePushRegistrationRepository()),
      flow: RestoreFlowStore())

    #expect(viewModel.levels == [.standard])
  }

  @Test("the screen shows the three levels and its Continue is the new copy")
  func screen() throws {
    let tree = try PrivacyLevelSetupScreen(viewModel: viewModel, onContinue: { _ in }).inspect()

    _ = try tree.find(text: L10n.string(.privacySetupTitle))
    _ = try tree.find(text: L10n.string(.privacyLevelStandard))
    _ = try tree.find(text: L10n.string(.privacyLevelTor))
    _ = try tree.find(text: L10n.string(.privacyLevelMaximum))
    _ = try tree.find(button: L10n.string(.privacySetupContinue))
  }
}
