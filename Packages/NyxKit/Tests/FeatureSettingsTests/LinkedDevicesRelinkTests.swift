import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureSettings

/// What Linked devices says of a device linked below maximum.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkedDevicesRelinkTests {
  private static func row(_ id: String, pending: Bool = false) -> LinkedDeviceRow {
    LinkedDeviceRow(id: id, name: id, platform: "ios", pending: pending)
  }

  @Test("a device linked below maximum is said on its row, and on itself when it is the linked one")
  func marksWhatWasLinkedBelow() async {
    let need = RelinkNeed(devices: [RelinkDevice(id: "a", name: "a")], thisDevice: true)
    let vm = LinkedDevicesViewModel(
      service: StillDevices(), relink: FakeRelinkService(need),
      pinStepUp: PinStepUpTesting.stepUp())

    await vm.refresh()

    #expect(vm.state.belowMaximum == need)
    let note = L10n.string(.maxAnonymityRelinkRow)
    #expect(LinkedDevicesScreen.supportingText(Self.row("a"), belowMaximum: need) == note)
    #expect(LinkedDevicesScreen.supportingText(Self.row("b"), belowMaximum: need) == "iOS")
    #expect(
      LinkedDevicesScreen.supportingText(Self.row("a", pending: true), belowMaximum: need)
        == L10n.string(.linkedDevicesPending))
  }
}

private struct StillDevices: LinkedDevicesService {
  func isMain() async -> Bool { true }
  func devices() async -> [LinkedDeviceRow] { [] }
  func check(_ text: String) async -> LinkCheck { .notACode }
  func link(_ code: LinkCode) async -> LinkOutcome { .failed }
  func unlink(_ id: String, lost: Bool) async -> UnlinkOutcome { .refused }
  func isMaximum() async -> Bool { false }
  func removal() async -> RemovalStatus { RemovalStatus() }
  func declareLost() async {}
  func linkStage() async -> LinkStage { .idle }
  func cancelLink() async {}
  func failureShown() async {}
  func dropStale() async {}
}
