import NyxDomain
import Testing
import os

@testable import FeatureSettings

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DiagnosticsViewModelTests {
  private let repository = FakeDiagnostics()
  private let viewModel: DiagnosticsViewModel

  init() {
    viewModel = DiagnosticsViewModel(repository: repository)
  }

  private func reaches(_ phase: DiagnosticsPhase) async {
    while viewModel.state.phase != phase { await Task.yield() }
  }

  @Test("the screen shows the lines of the log, and a report that waits")
  func showsTheLog() async {
    repository.lines = ["a", "b"]
    repository.pending = "7ZK3M-9Q0AB"

    await viewModel.onAppear()

    #expect(viewModel.state.lines == ["a", "b"])
    #expect(viewModel.state.phase == .kept(code: "7ZK3M-9Q0AB"))
  }

  @Test("Send seals the log, shows the code, sends, and leaves the log empty")
  func sends() async {
    repository.lines = ["a"]

    viewModel.onSendClicked()
    await reaches(.sent(code: "ABCDE-12345"))

    #expect(viewModel.state.lines.isEmpty)
    #expect(repository.sends.withLock { $0 } == 1)
  }

  @Test("a send that does not arrive keeps the code, and the next press sends again")
  func keepsTheReport() async {
    repository.sendFails = true

    viewModel.onSendClicked()
    await reaches(.kept(code: "ABCDE-12345"))

    repository.sendFails = false
    viewModel.onSendClicked()
    await reaches(.sent(code: "ABCDE-12345"))
  }

  @Test("a log that cannot be sealed says so")
  func failsToSeal() async {
    repository.sealFails = true

    viewModel.onSendClicked()
    await reaches(.failed)
  }

  @Test("Clear empties the log and the screen")
  func clears() async {
    repository.lines = ["a"]
    await viewModel.onAppear()

    await viewModel.onClearClicked()

    #expect(viewModel.state.lines.isEmpty)
    #expect(repository.cleared.withLock { $0 } == 1)
  }
}

private final class FakeDiagnostics: DiagnosticsRepository, @unchecked Sendable {
  var lines: [String] = []
  var pending: String?
  var sealFails = false
  var sendFails = false
  let sends = OSAllocatedUnfairLock(initialState: 0)
  let cleared = OSAllocatedUnfairLock(initialState: 0)

  struct Failure: Error {}

  func lines() async -> [String] { lines }
  func pendingCode() -> String? { pending }

  func seal() async throws -> String {
    if sealFails { throw Failure() }
    pending = "ABCDE-12345"
    return "ABCDE-12345"
  }

  func send() async throws {
    if sendFails { throw Failure() }
    sends.withLock { $0 += 1 }
    pending = nil
  }

  func clear() async {
    cleared.withLock { $0 += 1 }
    pending = nil
  }
}

@MainActor
struct DiagnosticsRawReportTests {
  @Test("the raw report is closed until the link is pressed, and closes again")
  func rawReportToggles() {
    let viewModel = DiagnosticsViewModel(repository: StubDiagnostics())

    #expect(!viewModel.state.rawShown)
    viewModel.onRawToggled()
    #expect(viewModel.state.rawShown)
    viewModel.onRawToggled()
    #expect(!viewModel.state.rawShown)
  }
}

private struct StubDiagnostics: DiagnosticsRepository {
  func lines() async -> [String] { [] }
  func pendingCode() -> String? { nil }
  func seal() async throws -> String { "" }
  func send() async throws {}
  func clear() async {}
}
