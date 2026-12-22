import NyxDomain
import Testing

@testable import FeatureOnboarding

/// nyx-android's `PostPinRouteViewModelTest`.
@MainActor
struct PostPinRouteViewModelTests {
  private let flow = RestoreFlowStore()
  private let viewModel: PostPinRouteViewModel

  init() {
    viewModel = PostPinRouteViewModel(flow: flow)
  }

  @Test("without a restore the PIN leads on to the choice of a privacy level")
  func withoutARestore() {
    #expect(viewModel.nextRoute() == .privacyLevelSetup)
    #expect(!viewModel.isRestore)
  }

  @Test("a chosen file restore skips the profile steps")
  func fileRestore() {
    flow.choose(.fromFile)

    #expect(viewModel.nextRoute() == .restoreFile)
    #expect(viewModel.isRestore)
  }

  @Test("a link chooses the privacy level before the code")
  func linkDevice() {
    flow.choose(.linkDevice)

    #expect(viewModel.nextRoute() == .privacyLevelSetup)
  }

  @Test("a chosen transfer goes to the transfer screen")
  func transferRestore() {
    flow.choose(.fromTransfer)

    #expect(viewModel.nextRoute() == .restoreTransfer)
  }

  @Test("the routes carry the names of Android's destinations")
  func routeNames() {
    #expect(
      PostPinRoute.allCases.map(\.rawValue) == [
        "restore_file", "restore_transfer", "privacy_level_setup",
      ])
  }
}
