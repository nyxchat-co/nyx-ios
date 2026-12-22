import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Linked devices: a linked device asks its main device for the history.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkedDevicesHistoryTests {
  private struct Service: LinkedDevicesService {
    func isMain() async -> Bool { false }
    func devices() async -> [LinkedDeviceRow] { [] }
    func check(_ text: String) async -> LinkCheck { .notACode }
    func link(_ code: LinkCode) async -> LinkOutcome { .failed }
    func unlink(_ id: String) async -> UnlinkOutcome { .refused }
    func linkStage() async -> LinkStage { .idle }
    func cancelLink() async {}
    func failureShown() async {}
    func dropStale() async {}
  }

  private final class Fetcher: HistoryFetcher {
    let outcome: HistoryFetchOutcome
    let calls = OSAllocatedUnfairLock(initialState: 0)

    init(_ outcome: HistoryFetchOutcome) { self.outcome = outcome }

    func fetch() async -> HistoryFetchOutcome {
      calls.withLock { $0 += 1 }
      return outcome
    }
  }

  private func viewModel(_ fetcher: Fetcher?) -> LinkedDevicesViewModel {
    LinkedDevicesViewModel(
      service: Service(), pinStepUp: PinStepUpTesting.stepUp(), history: fetcher)
  }

  struct Case: Sendable, CustomTestStringConvertible {
    let outcome: HistoryFetchOutcome
    let step: HistoryStep
    var testDescription: String { "\(outcome)" }
  }

  @Test(
    "the answer of the main device ends the history request in its step",
    arguments: [
      Case(outcome: .done, step: .done),
      Case(outcome: .noMainDevice, step: .failed),
      Case(outcome: .failed, step: .failed),
      Case(outcome: .mainAway, step: .mainAway),
      Case(outcome: .notOnNetwork, step: .notOnNetwork),
    ])
  func outcomeBecomesStep(_ item: Case) async {
    let fetcher = Fetcher(item.outcome)
    let viewModel = viewModel(fetcher)

    viewModel.onHistoryClicked()

    #expect(await waitUntil { viewModel.state.history == item.step })
    #expect(fetcher.calls.withLock { $0 } == 1)
  }

  @Test("a screen without a fetcher offers no history and a click does nothing")
  func withoutFetcher() {
    let viewModel = viewModel(nil)

    viewModel.onHistoryClicked()

    #expect(!viewModel.offersHistory)
    #expect(viewModel.state.history == .idle)
  }

  /// A main device whose link is at `stage`; Cancel and a shown failure are counted.
  private final class LinkingService: LinkedDevicesService, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(
      initialState: (stage: LinkStage.idle, cancels: 0, shown: 0))

    var stage: LinkStage {
      get { lock.withLock { $0.stage } }
      set { lock.withLock { $0.stage = newValue } }
    }
    var cancels: Int { lock.withLock { $0.cancels } }
    var shown: Int { lock.withLock { $0.shown } }

    func isMain() async -> Bool { true }
    func devices() async -> [LinkedDeviceRow] { [] }
    func check(_ text: String) async -> LinkCheck { .notACode }
    func link(_ code: LinkCode) async -> LinkOutcome { .failed }
    func unlink(_ id: String) async -> UnlinkOutcome { .refused }
    func linkStage() async -> LinkStage { stage }
    func cancelLink() async {
      lock.withLock {
        $0.cancels += 1
        $0.stage = .idle
      }
    }
    func failureShown() async {
      lock.withLock {
        $0.shown += 1
        $0.stage = .idle
      }
    }
    func dropStale() async {}
  }

  @Test(
    "the link is in progress exactly while it runs, and a failure shows once and clears the spinner"
  )
  func progressFollowsTheStage() async {
    let service = LinkingService()
    let viewModel = LinkedDevicesViewModel(service: service, pinStepUp: PinStepUpTesting.stepUp())
    await viewModel.refresh()
    #expect(!viewModel.state.linking)

    for running in [LinkStage.waiting, .preparing, .sending, .settling] {
      service.stage = running
      await viewModel.refresh()
      #expect(viewModel.state.linking)
    }

    service.stage = .failed
    await viewModel.refresh()
    await viewModel.refresh()

    #expect(!viewModel.state.linking)
    #expect(viewModel.state.notice == .failed)
    #expect(service.shown == 1)
  }

  @Test("Cancel ends the link and returns the screen to its link button")
  func cancelEndsTheLink() async {
    let service = LinkingService()
    service.stage = .sending
    let viewModel = LinkedDevicesViewModel(service: service, pinStepUp: PinStepUpTesting.stepUp())
    await viewModel.refresh()
    #expect(viewModel.state.linking)

    viewModel.onLinkCancelled()

    #expect(await waitUntil { service.cancels == 1 })
    #expect(await waitUntil { !viewModel.state.linking })
    #expect(viewModel.state.notice == nil)
  }
}
