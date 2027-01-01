import CoreGraphics
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import FeatureBackup

/// nyx-android's `LinkJoinViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkJoinViewModelTests {
  private let join = CountingJoin()
  private let setup = FakeSetupCompletion()
  private let progress = JoinProgress(workHold: BackupWorkHold())
  private let clock = TestClock()
  private let history = FakeHistoryWatching()
  private let flow = RestoreFlowStore()
  private let viewModel: LinkJoinViewModel

  init() {
    viewModel = LinkJoinViewModel(
      join: join, progress: progress, qrRenderer: NoQrRenderer(), setupCompletion: setup,
      flow: flow, history: history, prepare: {}, sleeper: clock)
  }

  @Test("each refusal the main device tells has a message of its own on the joining device")
  func refusalMessages() {
    let keys = LinkRefusal.told.map { LinkJoinScreen.message(of: $0) }

    #expect(Set(keys.map(\.rawValue)).count == LinkRefusal.told.count)
    #expect(LinkRefusal.allCases.allSatisfy { LinkRefusal(wireName: $0.wireName) == $0 })
  }

  @Test("the session opens before the first code and only once across a retry")
  func sessionOpensOnce() async {
    setup.onCall = { [join] in #expect(join.shown == 0) }
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })

    viewModel.showCode()
    #expect(await waitUntil { join.shown == 2 })

    #expect(setup.callCount == 1)
  }

  @Test("a code still on show is made anew before it lapses, and one that was scanned is not")
  func codeIsRenewed() async {
    join.code = "code"
    progress.set(.showingCode)
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })
    #expect(await clock.waitForSleepers(1, timeout: .seconds(2)))

    clock.advance(by: LinkCodec.renew)
    #expect(await waitUntil { join.shown == 2 })

    progress.set(.paired)
    #expect(await clock.waitForSleepers(1, timeout: .seconds(2)))
    clock.advance(by: LinkCodec.renew)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(join.shown == 2)
  }

  @Test("a join that ended by itself shows a new code and says it started over")
  func failedJoinShowsANewCode() async {
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })

    progress.set(.paired)
    #expect(await waitUntil { viewModel.state.step == .paired })
    progress.fail()

    #expect(await waitUntil { join.shown == 2 })
    #expect(viewModel.state.startedOver)
  }

  @Test(
    "a screen that comes to a join under way shows no code over it",
    arguments: [JoinStep.receiving, .importing])
  func noCodeOverAJoinUnderWay(step: JoinStep) async {
    progress.set(step)

    viewModel.start()

    #expect(await waitUntil { viewModel.state.step == step })
    #expect(join.shown == 0)
  }

  @Test("a join that is being undone is no code that failed")
  func undoIsNoFailedCode() async {
    progress.set(.startingOver)

    viewModel.start()
    #expect(await waitUntil { join.shown == 1 && viewModel.state.step == .startingOver })
    #expect(await advanceUntilIdle(viewModel, parkedJobs: 2))

    #expect(!viewModel.state.codeFailed)
  }

  @Test(
    "Cancel leaves a join that is complete or being undone alone",
    arguments: [
      JoinStep.done, .startingOver,
    ])
  func cancelLeavesAnEndedJoin(step: JoinStep) async {
    progress.set(step)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.step == step })

    viewModel.onCancelClicked()
    try? await Task.sleep(for: .milliseconds(100))

    #expect(setup.abandonedCount == 0)
    #expect(join.cancels == 0)
  }

  @Test("a screen reached past the choice on Welcome joins as a linked device")
  func choosesTheLinkAfterARestart() {
    viewModel.start()

    #expect(flow.mode == .linkDevice)
  }

  @Test("a complete join waits for the messages, and the app opens once they are here")
  func waitsForTheMessages() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    progress.set(.done)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.step == .done })
    #expect(!viewModel.state.canGoOn)
    #expect(history.awaited.last == true)

    history.set(.waiting)
    #expect(await waitUntil { viewModel.state.canGoOn })
    history.set(.settled)

    #expect(await events.next() == .goHome)
    #expect(history.awaited.last == false)
    #expect(flow.mode == nil)
  }

  @Test("the person may go on without the messages, and nobody waits on a screen that is away")
  func goesOnWithoutTheMessages() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    progress.set(.done)
    history.set(.receiving)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.canGoOn })

    viewModel.onScreenGone()
    #expect(history.awaited.last == false)
    viewModel.start()
    #expect(history.awaited.last == true)
    viewModel.onLaterClicked()

    #expect(await events.next() == .goHome)
    #expect(history.awaited.last == false)
  }

  @Test("nobody waits while the screen is away or the app is behind, whatever the history does")
  func onlyAScreenInFrontWaits() async {
    progress.set(.done)
    history.set(.receiving)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.history == .receiving })

    viewModel.onForegroundChanged(false)
    history.set(.needsTap)
    #expect(await waitUntil { viewModel.state.canGoOn && viewModel.state.history == .needsTap })
    #expect(history.awaited.last == false)

    viewModel.onForegroundChanged(true)
    #expect(history.awaited.last == true)

    viewModel.onScreenGone()
    history.set(.waiting)
    #expect(await waitUntil { viewModel.state.history == .waiting })
    #expect(history.awaited.last == false)
  }

  @Test("where nothing follows by itself the screen says so, and Try again is a tap")
  func leftToThePerson() async {
    progress.set(.done)
    history.set(.noSpace)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.history == .noSpace })
    #expect(viewModel.state.isLeftToPerson && viewModel.state.canGoOn)
    let lines = LinkJoinScreen.lines(for: .noSpace)
    #expect(lines.stage == .linkedHistoryFailed && lines.hint == .backupErrorNoSpace)
    #expect(LinkJoinScreen.lines(for: .needsTap).stage == .linkedHistoryStillThere)
    #expect(LinkJoinScreen.lines(for: .asking).stage == .linkedHistoryWaiting)

    viewModel.onMessagesClicked()

    #expect(history.tries == 1)
  }

  @Test("messages that are tried for before the join is complete are no matter of this screen")
  func noWaitBeforeTheJoinIsDone() async {
    history.set(.settled)
    progress.set(.receiving)
    viewModel.start()
    #expect(await waitUntil { viewModel.state.step == .receiving })

    #expect(viewModel.state.history == nil)
    #expect(!history.awaited.contains(true))
  }

  @Test("Cancel closes the session once, and the next code opens it again")
  func cancelClosesTheSession() async {
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })

    viewModel.onCancelClicked()
    viewModel.onCancelClicked()
    #expect(await waitUntil { setup.abandonedCount == 1 })
    #expect(await advanceUntilIdle(viewModel, parkedJobs: 2))
    #expect(setup.abandonedCount == 1)

    viewModel.showCode()
    #expect(await waitUntil { join.shown == 2 })
    #expect(setup.callCount == 2)
  }
}

private final class CountingJoin: JoinFlow {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var shown: Int { count.withLock { $0 } }
  var code: String? {
    get { text.withLock { $0 } }
    set { text.withLock { $0 = newValue } }
  }
  private let text = OSAllocatedUnfairLock<String?>(initialState: nil)

  func showCode() async -> String? {
    count.withLock { $0 += 1 }
    return code
  }

  var cancels: Int { cancelled.withLock { $0 } }
  private let cancelled = OSAllocatedUnfairLock(initialState: 0)

  func cancel() async { cancelled.withLock { $0 += 1 } }

  func isPending() async -> Bool { false }
}

private struct NoQrRenderer: QrCodeRenderer {
  struct Failure: Error {}

  func render(content: String, sizePixels: Int) throws -> CGImage { throw Failure() }
}
