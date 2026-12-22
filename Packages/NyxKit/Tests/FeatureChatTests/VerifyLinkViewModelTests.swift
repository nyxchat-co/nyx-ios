import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The sheet of a verification link opened from outside: nyx-android's `VerifyLinkViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct VerifyLinkViewModelTests {
  private let verification = FakeContactVerificationRepository()
  private let store = PendingVerifyLinkStore()
  private let link = VerifyLinkCodec.encode(
    mine: "did:peer:2.EzTheirs", theirs: "did:peer:2.EzMine")

  private func viewModel(isLocked: Bool = false) -> VerifyLinkViewModel {
    VerifyLinkViewModel(
      store: store, resolveVerifyLink: ResolveVerifyLinkUseCase(verification: verification),
      confirmVerifyLink: ConfirmVerifyLinkUseCase(verification: verification),
      isLocked: { isLocked })
  }

  private func observing(_ viewModel: VerifyLinkViewModel) -> Task<Void, Never> {
    Task { await viewModel.observe() }
  }

  @Test("no link keeps it idle and looks at no chat")
  func idleWithoutALink() async {
    let viewModel = viewModel()
    let task = observing(viewModel)
    await Task.yield()
    task.cancel()
    await task.value

    #expect(viewModel.state == .idle)
    #expect(verification.calls.isEmpty)
  }

  @Test(
    "each answer of the lookup is its own state",
    arguments: [
      (
        LinkMatch.match(conversationId: "chat", contactName: "Bojana"),
        VerifyLinkUiState.confirm(conversationId: "chat", contactName: "Bojana")
      ),
      (LinkMatch.own, VerifyLinkUiState.own),
      (LinkMatch.none, VerifyLinkUiState.noMatch),
    ])
  func stateOfTheLookup(match: LinkMatch, expected: VerifyLinkUiState) async {
    verification.stub { $0.resolveLink = { _ in match } }
    let viewModel = viewModel()
    let task = observing(viewModel)
    store.offer(link)

    await waitUntil { viewModel.state == expected }
    task.cancel()

    #expect(viewModel.state == expected)
  }

  @Test("confirming marks the chat verified by the link and forgets the link")
  func confirmMarksByLink() async {
    let viewModel = viewModel()

    store.offer(link)
    viewModel.onConfirmed("chat")

    await waitUntil {
      verification.calls.contains(.markVerified(conversationId: "chat", via: .link))
    }
    #expect(verification.calls.contains(.markVerified(conversationId: "chat", via: .link)))
    await storeEmptied()
    #expect(await storeIsEmpty())
  }

  @Test("dismissing, and a write that fails, forget the link")
  func dismissAndFailureForgetTheLink() async {
    let viewModel = viewModel()
    store.offer(link)
    viewModel.onDismissed()
    #expect(await storeIsEmpty())

    verification.stub { $0.markVerified = { _, _ in throw LookupFailure() } }
    store.offer(link)
    viewModel.onConfirmed("chat")
    await storeEmptied()
    #expect(await storeIsEmpty())
  }

  @Test("a lookup that fails forgets the link and falls back to idle")
  func failedLookupFallsBack() async {
    verification.stub { $0.resolveLink = { _ in throw LookupFailure() } }
    let viewModel = viewModel()
    let task = observing(viewModel)
    store.offer(link)

    await storeEmptied()
    task.cancel()

    #expect(await storeIsEmpty())
    #expect(viewModel.state == .idle)
  }

  @Test("a lookup or a confirm the lock cut short keeps the link for the next PIN")
  func lockKeepsTheLink() async {
    verification.stub {
      $0.resolveLink = { _ in throw LookupFailure() }
      $0.markVerified = { _, _ in throw LookupFailure() }
    }
    let locked = viewModel(isLocked: true)
    let task = observing(locked)
    store.offer(link)
    locked.onConfirmed("chat")
    await waitUntil { verification.calls.count == 2 && locked.runningJobCount == 0 }
    task.cancel()
    await task.value
    #expect(!(await storeIsEmpty()))

    verification.stub { $0.resolveLink = { _ in .own } }
    let unlocked = viewModel()
    let next = observing(unlocked)
    await waitUntil { unlocked.state == .own }
    next.cancel()
    #expect(unlocked.state == .own)
  }

  private func storeEmptied() async {
    for _ in 0..<2_000 where !(await storeIsEmpty()) {
      try? await Task.sleep(for: .milliseconds(1))
    }
  }

  private func storeIsEmpty() async -> Bool {
    for await waiting in store.awaiting { return waiting == nil }
    return true
  }
}

private struct LookupFailure: Error {}
