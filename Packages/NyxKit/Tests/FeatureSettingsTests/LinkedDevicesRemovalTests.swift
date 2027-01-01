import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings

/// Removing a linked device, and what Linked devices says of a removal.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkedDevicesRemovalTests {
  private static func row(pending: Bool = false, cannotBeCut: Bool = false) -> LinkedDeviceRow {
    LinkedDeviceRow(
      id: "a", name: "Mac", platform: "macos", pending: pending, cannotBeCut: cannotBeCut)
  }

  private func viewModel(_ service: RecordingDevices) -> LinkedDevicesViewModel {
    LinkedDevicesViewModel(
      service: service, relink: FakeRelinkService(RelinkNeed()),
      pinStepUp: PinStepUpTesting.stepUp())
  }

  @Test(
    "Remove and lost or stolen each remove the device, and only the second as lost",
    arguments: [false, true])
  func removes(lost: Bool) async throws {
    let service = RecordingDevices()
    let vm = viewModel(service)
    await vm.refresh()
    vm.onRemoveClicked(Self.row())

    if lost { vm.onLostOrStolen() } else { vm.onRemoveConfirmed() }
    #expect(service.calls.isEmpty)
    await PinStepUpTesting.pass(vm.stepUp)

    #expect(await PinStepUpTesting.wait { service.calls == ["unlink a \(lost)"] })
  }

  @Test("a removal that failed is said")
  func failed() async throws {
    let service = RecordingDevices()
    service.outcome = .failed
    let vm = viewModel(service)
    await vm.refresh()
    vm.onRemoveClicked(Self.row())
    vm.onRemoveConfirmed()
    await PinStepUpTesting.pass(vm.stepUp)

    #expect(await PinStepUpTesting.wait { vm.error != nil })
  }

  @Test("a removed device can be said lost only while that sends something, after the PIN")
  func declares() async throws {
    let service = RecordingDevices()
    let vm = viewModel(service)
    service.status = RemovalStatus(untold: 2)
    await vm.refresh()
    vm.onRemovedClicked()
    #expect(!vm.state.declaring)

    service.status = RemovalStatus(untold: 2, waiting: true)
    await vm.refresh()
    vm.onRemovedClicked()
    #expect(vm.state.declaring)
    vm.onRemovedLost()
    #expect(!vm.state.declaring && service.calls.isEmpty)
    await PinStepUpTesting.pass(vm.stepUp)

    #expect(await PinStepUpTesting.wait { service.calls == ["declare"] })
  }

  @Test("the remove dialog says when to choose lost at Maximum and for a device with no closing")
  func dialog() {
    let when = L10n.string(.linkedDevicesLostWhen)
    let plain = LinkedDevicesScreen.removalMessage(Self.row(), maximum: false)
    let maximum = LinkedDevicesScreen.removalMessage(Self.row(), maximum: true)
    let old = LinkedDevicesScreen.removalMessage(Self.row(cannotBeCut: true), maximum: false)
    let pending = LinkedDevicesScreen.removalMessage(
      Self.row(pending: true, cannotBeCut: true), maximum: true)

    #expect(!plain.contains(when) && maximum.contains(when) && old.contains(when))
    #expect(plain.hasSuffix(L10n.string(.linkedDevicesLostCost)))
    #expect(maximum.hasSuffix(L10n.string(.linkedDevicesLostCostMaximum)))
    #expect(pending == L10n.string(.linkedDevicesRemoveMessage, "Mac"))
  }

  @Test("the row says a device cannot be cut off, and the line counts contacts not told")
  func lines() {
    let none = RelinkNeed()
    #expect(
      LinkedDevicesScreen.supportingText(Self.row(cannotBeCut: true), belowMaximum: none)
        == L10n.string(.linkedDevicesCannotCut))
    #expect(
      LinkedDevicesScreen.removedText(RemovalStatus(untold: 3))
        == L10n.plural(.linkedDevicesUntold, count: 3))
    #expect(
      LinkedDevicesScreen.removedText(RemovalStatus(held: true))
        == L10n.string(.linkedDevicesNotCut))
  }
}

private final class RecordingDevices: LinkedDevicesService {
  private let recorded = OSAllocatedUnfairLock(initialState: [String]())
  private let told = OSAllocatedUnfairLock(initialState: RemovalStatus())

  private let result = OSAllocatedUnfairLock(initialState: UnlinkOutcome.removed)

  var calls: [String] { recorded.withLock { $0 } }

  var outcome: UnlinkOutcome {
    get { result.withLock { $0 } }
    set { result.withLock { $0 = newValue } }
  }

  var status: RemovalStatus {
    get { told.withLock { $0 } }
    set { told.withLock { $0 = newValue } }
  }

  func isMain() async -> Bool { true }
  func devices() async -> [LinkedDeviceRow] { [] }
  func check(_ text: String) async -> LinkCheck { .notACode }
  func link(_ code: LinkCode) async -> LinkOutcome { .failed }

  func unlink(_ id: String, lost: Bool) async -> UnlinkOutcome {
    recorded.withLock { $0.append("unlink \(id) \(lost)") }
    return outcome
  }

  func isMaximum() async -> Bool { false }
  func removal() async -> RemovalStatus { status }
  func declareLost() async { recorded.withLock { $0.append("declare") } }
  func linkStage() async -> LinkStage { .idle }
  func cancelLink() async {}
  func failureShown() async {}
  func dropStale() async {}
}
