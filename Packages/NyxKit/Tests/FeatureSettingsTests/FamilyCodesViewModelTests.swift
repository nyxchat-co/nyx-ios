import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureSettings

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FamilyCodesViewModelTests {
  private func makeViewModel(codes: [String] = ["a"]) -> (
    FamilyCodesViewModel, FakeFamilyCodesService
  ) {
    let service = FakeFamilyCodesService(codes: codes)
    return (FamilyCodesViewModel(service: service), service)
  }

  private func settle(_ viewModel: FamilyCodesViewModel) async {
    while viewModel.runningJobCount > 0 { await Task.yield() }
  }

  @Test("opening lists the codes")
  func appears() async {
    let (viewModel, _) = makeViewModel(codes: ["a", "b"])

    viewModel.onAppear()
    await settle(viewModel)

    #expect(viewModel.state.codes == ["a", "b"])
  }

  @Test(
    "what the issuer answered becomes the codes or an error",
    arguments: [
      (SlotsResult.done(["a", "b"]), ["a", "b"], FamilyCodesError?.none),
      (.noFamilyPurchase, ["a"], .noPurchase),
      (.full, ["a"], .full),
      (.rejected, ["a"], .rejected),
      (.failed, ["a"], .failed),
    ])
  func result(result: SlotsResult, codes: [String], error: FamilyCodesError?) async {
    let (viewModel, service) = makeViewModel()
    service.update { $0.result = result }
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onAddClicked()
    await settle(viewModel)

    #expect(viewModel.state.codes == codes)
    #expect(viewModel.state.error == error)
    #expect(!viewModel.state.isBusy)
  }

  @Test("a second tap while the first waits is ignored")
  func busyIgnoresTaps() async {
    let (viewModel, service) = makeViewModel()

    viewModel.onAddClicked()
    viewModel.onAddClicked()
    await settle(viewModel)

    #expect(service.calls == ["add"])
  }

  @Test("an add the service wants confirmed is asked first, and only the confirmed one is sent")
  func addAsks() async {
    let (viewModel, service) = makeViewModel(codes: [])
    service.update { $0.result = .unconfirmed }
    viewModel.onAddClicked()
    await settle(viewModel)
    #expect(viewModel.state.confirmingAdd)
    #expect(viewModel.state.error == nil)

    viewModel.onAddDismissed()
    viewModel.onAddConfirmed()
    await settle(viewModel)
    #expect(service.calls == ["add"])

    viewModel.onAddClicked()
    await settle(viewModel)
    service.update { $0.result = nil }
    viewModel.onAddConfirmed()
    await settle(viewModel)

    #expect(service.calls == ["add", "add", "add:confirmed"])
    #expect(viewModel.state.codes == ["new"])
    #expect(!viewModel.state.confirmingAdd)
  }

  @Test("a removal is asked first, and only the confirmed one is sent")
  func removeAsks() async {
    let (viewModel, service) = makeViewModel(codes: ["a", "b"])
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onRemoveClicked("a")
    await settle(viewModel)
    #expect(viewModel.state.removing == "a")
    #expect(!viewModel.state.removingCancelsOthers)
    viewModel.onRemoveDismissed()
    viewModel.onRemoveConfirmed()
    await settle(viewModel)
    #expect(service.calls.isEmpty)

    service.update { $0.knowsAll = false }
    viewModel.onRemoveClicked("a")
    await settle(viewModel)
    #expect(viewModel.state.removingCancelsOthers)
    viewModel.onRemoveConfirmed()
    await settle(viewModel)

    #expect(service.calls == ["remove:a"])
    #expect(viewModel.state.codes == ["b"])
    #expect(viewModel.state.removing == nil)
  }

  @Test("a rejected set offers the reset, which is asked first and empties the list")
  func resetAfterRejection() async {
    let (viewModel, service) = makeViewModel(codes: ["a", "b"])
    viewModel.onAppear()
    await settle(viewModel)
    service.update { $0.result = .rejected }
    viewModel.onAddClicked()
    await settle(viewModel)
    #expect(viewModel.state.isRejected)

    service.update { $0.result = nil }
    viewModel.onResetClicked()
    viewModel.onResetDismissed()
    viewModel.onResetConfirmed()
    await settle(viewModel)
    #expect(service.calls == ["add"])

    viewModel.onResetClicked()
    viewModel.onResetConfirmed()
    await settle(viewModel)

    #expect(service.calls == ["add", "reset"])
    #expect(viewModel.state.codes.isEmpty)
    #expect(!viewModel.state.isRejected)
    #expect(viewModel.state.error == nil)
  }

  @Test("a reset that fails keeps the codes and the way to try again")
  func failedReset() async {
    let (viewModel, service) = makeViewModel(codes: ["a"])
    viewModel.onAppear()
    await settle(viewModel)
    service.update { $0.result = .rejected }
    viewModel.onAddClicked()
    await settle(viewModel)

    service.update { $0.result = .failed }
    viewModel.onResetClicked()
    viewModel.onResetConfirmed()
    await settle(viewModel)

    #expect(viewModel.state.codes == ["a"])
    #expect(viewModel.state.error == .failed)
    #expect(viewModel.state.isRejected)
  }

  @Test("a refused removal keeps the code listed")
  func refusedRemovalKeepsCode() async {
    let (viewModel, service) = makeViewModel(codes: ["a"])
    viewModel.onAppear()
    await settle(viewModel)
    service.update { $0.result = .rejected }

    viewModel.onRemoveClicked("a")
    await settle(viewModel)
    viewModel.onRemoveConfirmed()
    await settle(viewModel)

    #expect(viewModel.state.codes == ["a"])
    #expect(viewModel.state.error == .rejected)
  }
}
