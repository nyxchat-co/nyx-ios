import CoreGraphics
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureBackup

/// nyx-android's `SendTransferViewModelTest`. The mocked `CloseOpenWhistlesUseCase` and
/// `RetireDeviceUseCase` are the real ones over fakes that write to one timeline, so the order of
/// the steps is read from it. `FakeSocketHold` records `holdDown` and `release` as Android's
/// `events` "down" and "reconnect".
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SendTransferViewModelTests {
  private final class Teardown: SessionTeardown {
    @MainActor func onLogout() async throws {}
  }

  private final class Wipe: DeviceWipe {
    let timeline: Timeline
    let failures: Replies<Bool>

    init(_ timeline: Timeline, failures: Replies<Bool>) {
      self.timeline = timeline
      self.failures = failures
    }

    func wipe() async throws {
      timeline.record("retire")
      if failures.next() { throw TestFailure("disk") }
    }
  }

  private struct Notice: ErasedNoticeStore {
    func mark(_ notice: ErasedNotice) {}
    func consume() -> ErasedNotice? { nil }
  }

  private struct Routing: ErasedPhoneRouting {
    let timeline: Timeline
    func routeToWelcome() { timeline.record("route") }
  }

  private let key = [UInt8](repeating: 9, count: 32)
  private let sender = FakeTransferSender(qr: "the-qr")
  private let archive = TestBackupArchive()
  private let messages = FakeMessageRepository()
  private let whistles = FakeWhistleRepository()
  private let renderer = FakeQrCodeRenderer()
  private let socket = FakeSocketHold()
  private let workHold = BackupWorkHold()
  private let clock = TestClock()
  private let timeline = Timeline()
  private let run: SendTransferRun
  private let viewModel: SendTransferViewModel
  private let closeWhistles: CloseOpenWhistlesUseCase

  /// `wipeFailures` answers whether each erase fails; the default never does.
  init(wipeFailures: Replies<Bool> = Replies(false)) {
    let sessions = FakeTransferSessions()
    sessions.enqueue(sender)
    sender.setPairing(sas: "123456", key: key)
    let timeline = timeline
    let conversation = Conversation(
      id: "w-1", name: "w-1", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: .whistle,
      status: .active, avatarUrl: nil)
    messages.stub { $0.getConversationsIncludingHidden = { TestStreams.of([conversation]) } }
    whistles.stub {
      $0.closeWhistle = { _, _ in
        timeline.record("whistles")
        return .success(())
      }
    }
    run = SendTransferRun(
      sessions: sessions, sendArchive: SendTransferArchiveUseCase(archive: archive),
      retireDevice: RetireDeviceUseCase(
        teardown: Teardown(), disconnectWebSocket: StubNoParamsUseCase(.success(())),
        wipe: Wipe(timeline, failures: wipeFailures), erasedNotice: Notice(),
        routing: Routing(timeline: timeline)),
      qrRenderer: renderer, socketHold: socket, workHold: workHold, clock: clock)
    closeWhistles = CloseOpenWhistlesUseCase(
      getConversations: GetConversationsIncludingHiddenUseCase(messageRepository: messages),
      closeWhistle: CloseWhistleUseCase(whistleRepository: whistles))
    viewModel = SendTransferViewModel(
      run: run, closeOpenWhistles: closeWhistles, pinStepUp: PinStepUpTesting.stepUp())
  }

  private var phase: SendTransferPhase { viewModel.state.phase }

  private var isShowingQr: Bool {
    if case .showingQr = phase { true } else { false }
  }

  private var isEnteringDigits: Bool {
    if case .enterDigits = phase { true } else { false }
  }

  private var failure: SendTransferFailure? {
    if case .failed(let failure) = phase { failure } else { nil }
  }

  private func finish() async {
    #expect(await NyxTestSupport.advanceUntilIdle(run, parkedJobs: 0, timeout: .seconds(10)))
  }

  private func startAndPair() async {
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })
    sender.pair()
    #expect(await waitUntil { isEnteringDigits })
  }

  private func reachSending() async {
    await startAndPair()
    viewModel.onDigitsEntered("123456")
  }

  private var wasWhistleListRead: Bool {
    messages.calls.contains(.getConversationsIncludingHidden)
  }

  @Test("starting shows the QR with the countdown and then asks for the digits once paired")
  func startShowsTheQrAndThenTheDigits() async {
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })

    guard case .showingQr(let qr, let secondsLeft) = phase else { return }
    #expect(qr != nil)
    #expect(secondsLeft == 120)
    #expect(renderer.calls == [FakeQrCodeRenderer.Call(content: "the-qr", sizePixels: 720)])
    for second in 1...3 {
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: .seconds(1))
      #expect(
        await waitUntil {
          if case .showingQr(_, let left) = phase { left == 120 - second } else { false }
        })
    }

    sender.pair()
    #expect(await waitUntil { isEnteringDigits })
    #expect(phase == .enterDigits(wrongEntries: 0))
  }

  @Test("a QR that cannot be drawn is shown as none and the session goes on")
  func undrawableQrIsNone() async {
    renderer.stub { $0.render = { _, _ in throw TestFailure("no memory") } }

    viewModel.onStartClicked()

    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })

    #expect(phase == .showingQr(qr: nil, secondsLeft: 120))
  }

  @Test("no network ends in a failure that names it and leaves the phone alone")
  func noNetworkLeavesThePhoneAlone() async {
    sender.failOpen(with: .noNetwork)

    viewModel.onStartClicked()

    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { failure != nil })

    #expect(failure == .transfer(.noNetwork))
    #expect(!timeline.events.contains("retire"))
    #expect(!workHold.isActive)
  }

  @Test("a wrong digit entry counts, and the third one fails the session without erasing")
  func thirdWrongEntryFailsTheSession() async {
    await startAndPair()

    viewModel.onDigitsEntered("000000")
    #expect(phase == .enterDigits(wrongEntries: 1))
    viewModel.onDigitsEntered("111111")
    viewModel.onDigitsEntered("222222")
    #expect(await waitUntil { failure != nil })

    #expect(failure == .transfer(.sasRejected))
    #expect(!timeline.events.contains("retire"))
    #expect(!wasWhistleListRead)
  }

  @Test(
    "whistles close first, then the socket goes down for the whole stream, then the phone is erased only after the acknowledgement"
  )
  func stepsRunInOrder() async {
    let socket = socket
    let timeline = timeline
    archive.onCall = {
      timeline.record("archive")
      timeline.record("socket down=\(socket.isDown)")
    }

    await reachSending()
    #expect(await waitUntil { phase == .waitingForNewPhone })
    // The archive is written, the new phone has not answered: the phone is not erased yet.
    #expect(timeline.events == ["whistles", "archive", "socket down=true"])
    #expect(socket.calls == [.holdDown])

    sender.completeImported(true)
    await finish()

    #expect(timeline.events == ["whistles", "archive", "socket down=true", "retire", "route"])
    #expect(
      socket.calls == [.holdDown, .release(reconnect: false)],
      "the hold is lifted after the erase, without a dial: an account set up next must connect")
    #expect(!workHold.isActive, "the app lock of a next account is not held off")
    #expect(phase == .done)
    #expect(archive.sessionKey == key)
    #expect(sender.key?.withUnsafeBytes { Array($0) } == [UInt8](repeating: 0, count: 32))
  }

  @Test("no acknowledgement reconnects the socket and leaves the phone in service")
  func noAcknowledgementLeavesThePhoneInService() async {
    await reachSending()
    #expect(await waitUntil { phase == .waitingForNewPhone })

    sender.completeImported(false)
    #expect(await waitUntil { failure != nil })

    #expect(failure == .noAcknowledgement)
    #expect(!timeline.events.contains("retire"))
    #expect(socket.calls == [.holdDown, .release(reconnect: true)])
    #expect(sender.calls.contains(.cancel))
    #expect(!workHold.isActive)
    #expect(sender.key?.withUnsafeBytes { Array($0) } == [UInt8](repeating: 0, count: 32))
  }

  @Test("a failure while the hold is being set lifts the hold that lands after it")
  func failureWhileTheHoldIsBeingSet() async {
    let gate = TestGate()
    socket.holdDownWaits(for: gate)
    await reachSending()
    #expect(await waitUntil { socket.holdDownsEntered == 1 })

    // The channel fails; the release comes before the hold takes effect
    sender.fail(with: .peerClosed)
    #expect(await waitUntil { failure != nil })
    gate.open()
    #expect(await waitUntil { socket.calls.count >= 3 })
    await finish()

    #expect(!socket.isDown, "the hold set after the release was lifted: \(socket.calls)")
    #expect(!workHold.isActive)
  }

  @Test("a failure while the whistles close holds the socket down never")
  func failureBeforeTheHoldStarts() async {
    // Closing a whistle waits for the test, and finishes with its answer once the job is stopped
    let closing = TestGate()
    let entered = TestGate()
    whistles.stub {
      $0.closeWhistle = { _, _ in
        entered.open()
        try? await closing.wait()
        return .success(())
      }
    }
    await reachSending()
    try? await entered.wait()

    sender.fail(with: .peerClosed)
    #expect(await waitUntil { failure != nil })
    closing.open()
    await finish()

    #expect(socket.calls.isEmpty, "the socket was never held: \(socket.calls)")
    #expect(!socket.isDown)
    #expect(!workHold.isActive)
  }

  @Test("a failed archive reconnects the socket and leaves the phone in service")
  func failedArchiveLeavesThePhoneInService() async {
    archive.result = TestBackupArchive.failed(.io())

    await reachSending()
    #expect(await waitUntil { failure != nil })

    #expect(failure == .archive)
    #expect(!timeline.events.contains("retire"))
    #expect(socket.calls == [.holdDown, .release(reconnect: true)])
    #expect(!workHold.isActive)
  }

  @Test("the socket is untouched when the transfer fails before the digits matched")
  func socketIsUntouchedBeforeTheDigitsMatched() async {
    await startAndPair()

    sender.fail(with: .peerClosed)
    #expect(await waitUntil { failure != nil })

    #expect(socket.calls.isEmpty)
    #expect(!wasWhistleListRead)
    #expect(!workHold.isActive)
  }

  @Test("the app lock is held off from the start of the session until it ends")
  func appLockIsHeldForTheSession() async {
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })
    #expect(workHold.isActive)

    viewModel.onCancelClicked()

    #expect(!workHold.isActive)
  }

  @Test("the peer leaving mid transfer fails it without erasing")
  func peerLeavingMidTransferFailsIt() async {
    let sender = sender
    archive.onCall = { sender.fail(with: .peerClosed) }

    await reachSending()
    #expect(await waitUntil { failure != nil })
    await finish()

    #expect(failure != nil)
    #expect(!timeline.events.contains("retire"))
    #expect(socket.calls == [.holdDown, .release(reconnect: true)])
  }

  @Test("cancelling before the digits returns to the explainer and ends the session")
  func cancelReturnsToTheExplainer() async {
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })

    viewModel.onCancelClicked()
    #expect(phase == .explainer)
    // The session's channel ends with `cancelled` as the real one does: its failure is not shown.
    await finish()

    #expect(phase == .explainer)
    #expect(sender.calls.contains(.cancel))
    #expect(!timeline.events.contains("retire"))
  }

  @Test("rejecting the digits ends the session and returns to the explainer")
  func rejectingTheDigitsEndsTheSession() async {
    await startAndPair()

    viewModel.onCancelClicked()
    await finish()

    #expect(phase == .explainer)
    #expect(sender.calls.contains(.rejectSas))
  }

  @Test("a failed erase after the acknowledgement offers a retry of the erase only")
  func failedEraseOffersARetryOfTheEraseOnly() async {
    let model = SendTransferViewModelTests(wipeFailures: Replies(true, false))

    await model.reachSending()
    #expect(await waitUntil { model.phase == .waitingForNewPhone })
    model.sender.completeImported(true)
    #expect(await waitUntil { model.failure != nil })
    #expect(model.failure == .retireFailed)
    #expect(model.workHold.isActive, "the holds stay while the erase can still be retried")
    #expect(model.socket.calls == [.holdDown])

    model.viewModel.onRetryErase()
    #expect(await waitUntil { model.phase == .done })

    #expect(model.timeline.events.filter { $0 == "whistles" }.count == 1)
    #expect(model.timeline.events.filter { $0 == "retire" }.count == 2)
    #expect(model.socket.calls == [.holdDown, .release(reconnect: false)])
    #expect(!model.workHold.isActive)
    #expect(!model.sender.calls.contains(.rejectSas))
  }

  @Test("a retry of the erase is refused unless the erase failed")
  func retryIsRefusedUnlessTheEraseFailed() async {
    viewModel.onRetryErase()
    await finish()

    #expect(phase == .explainer)
    #expect(timeline.events.isEmpty)
  }

  @Test("trying again after a failure returns to the explainer for a fresh session")
  func tryAgainReturnsToTheExplainer() async {
    sender.failOpen(with: .noNetwork)
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { failure != nil })

    viewModel.onTryAgain()

    #expect(phase == .explainer)
  }

  @Test(
    "clearing the screen mid transfer, as the app lock does, ends nothing: the new phone's acknowledgement still erases this one"
  )
  func clearingTheScreenKeepsTheTransferRunning() async {
    await reachSending()
    #expect(await waitUntil { phase == .waitingForNewPhone })

    viewModel.clear()

    #expect(!sender.calls.contains(.cancel))
    #expect(socket.calls == [.holdDown])
    #expect(workHold.isActive)
    #expect(run.hasStateToShow)

    sender.completeImported(true)
    await finish()

    #expect(run.state.phase == .done)
    #expect(timeline.events.contains("retire"))
    #expect(socket.calls == [.holdDown, .release(reconnect: false)])
    #expect(!workHold.isActive)

    // The phone is on Welcome: the next account starts a fresh transfer
    SendTransferViewModel(
      run: run, closeOpenWhistles: closeWhistles, pinStepUp: PinStepUpTesting.stepUp()
    ).clear()
    #expect(run.state.phase == .explainer)
  }

  @Test("a wipe during a transfer cancels the transfer first, and the wipe still completes")
  func wipeCancelsARunningTransfer() async throws {
    await reachSending()
    #expect(await waitUntil { phase == .waitingForNewPhone })

    // What every wipe, logout and duress erase does first
    await run.stopForErase()
    try await Wipe(timeline, failures: Replies(false)).wipe()

    #expect(sender.calls.contains(.cancel))
    #expect(socket.calls == [.holdDown, .release(reconnect: false)])
    #expect(!workHold.isActive)
    #expect(run.state.phase == .explainer)
    #expect(run.runningJobCount == 0)
    #expect(timeline.events.last == "retire")
  }

  @Test("a screen that opens after the lock shows the transfer where it is")
  func aNewScreenShowsTheRunningTransfer() async {
    await reachSending()
    #expect(await waitUntil { phase == .waitingForNewPhone })
    viewModel.clear()

    let reopened = SendTransferViewModel(
      run: run, closeOpenWhistles: closeWhistles, pinStepUp: PinStepUpTesting.stepUp())

    #expect(reopened.state.phase == .waitingForNewPhone)
  }

  @Test(
    "a failure the user has not seen waits for the next visit; one they have seen is cleared",
    arguments: [
      (seen: false, phase: SendTransferPhase.failed(.transfer(.noNetwork))),
      (seen: true, phase: SendTransferPhase.explainer),
    ])
  func screenGoneClearsOnlyASeenFailure(seen: Bool, phase expected: SendTransferPhase) async {
    sender.failOpen(with: .noNetwork)
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { failure != nil })
    if seen { viewModel.onOutcomeShown() }

    viewModel.clear()

    #expect(run.state.phase == expected)
  }

  @Test(
    "a failed erase stays for the next visit even once seen, as the user still has to finish it")
  func aFailedEraseIsNotCleared() async {
    let model = SendTransferViewModelTests(wipeFailures: Replies(true, false))
    await model.reachSending()
    #expect(await waitUntil { model.phase == .waitingForNewPhone })
    model.sender.completeImported(true)
    #expect(await waitUntil { model.failure == .retireFailed })
    model.viewModel.onOutcomeShown()

    model.viewModel.clear()

    #expect(model.run.state.phase == .failed(.retireFailed))
  }

  // MARK: PIN step-up

  @Test("starting asks for the PIN first and opens no session before it is right")
  func startAsksForThePin() async {
    viewModel.onStartClicked()

    #expect(await waitUntil { viewModel.stepUp.state != nil })
    #expect(phase == .explainer)
    #expect(sender.calls.isEmpty)
    #expect(!workHold.isActive)

    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { isShowingQr })
  }

  @Test("closing the PIN prompt leaves the explainer and starts nothing")
  func closingThePromptStartsNothing() async {
    viewModel.onStartClicked()
    #expect(await waitUntil { viewModel.stepUp.state != nil })

    viewModel.stepUp.dismiss()

    #expect(phase == .explainer)
    #expect(sender.calls.isEmpty)
    #expect(!workHold.isActive)
  }
}
