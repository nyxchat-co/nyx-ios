import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureBackup

/// nyx-android's `RestoreTransferViewModelTest`. `FakeTransferReceiver` records the order of its
/// acknowledgement and `FakeSetupCompletion` the session start in one `Timeline`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestoreTransferViewModelTests {
  private let key = [UInt8](repeating: 9, count: 32)
  private let timeline = Timeline()
  private let receiver: FakeTransferReceiver
  private let archive = TestBackupArchive()
  private let setup = FakeSetupCompletion()
  private let flow = RestoreFlowStore()
  private let sessions = FakeTransferSessions()
  private let clock = TestClock()
  private let viewModel: RestoreTransferViewModel

  init() {
    receiver = FakeTransferReceiver(timeline: timeline)
    receiver.setPairing(sas: "654321", key: key)
    sessions.enqueue(receiver)
    flow.choose(.fromTransfer)
    let timeline = timeline
    setup.onCall = { timeline.record("session") }
    viewModel = RestoreTransferViewModel(
      sessions: sessions, restoreFromTransfer: RestoreFromTransferUseCase(archive: archive),
      setupCompletion: setup, flow: flow, hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true),
      clock: clock)
  }

  @Test("warns while the phone has no passcode, and reads it once")
  func warnsWithoutPasscode() {
    func model(_ stub: StubNoParamsSyncUseCase<Bool>) -> RestoreTransferViewModel {
      RestoreTransferViewModel(
        sessions: FakeTransferSessions(),
        restoreFromTransfer: RestoreFromTransferUseCase(archive: archive),
        setupCompletion: setup, flow: flow, hasSecureLockScreenUseCase: stub)
    }
    #expect(!viewModel.showNoScreenLockWarning)
    #expect(model(StubNoParamsSyncUseCase(false)).showNoScreenLockWarning)
    let unreadable = StubNoParamsSyncUseCase(true)
    unreadable.stub(throwing: TestFailure("unreadable"))
    #expect(!model(unreadable).showNoScreenLockWarning)
  }

  private var phase: RestoreTransferPhase { viewModel.state.phase }

  private var isShowingDigits: Bool {
    if case .showingDigits = phase { true } else { false }
  }

  private func finish() async {
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel, parkedJobs: 0))
  }

  private func scanAndConfirm() async {
    viewModel.onQrScanned("code")
    #expect(await waitUntil { isShowingDigits })
    receiver.confirm()
  }

  @Test("the first scanned code connects and the six digits show for the old phone")
  func firstCodeShowsTheDigits() async {
    viewModel.onQrScanned("scanned-code")
    #expect(await waitUntil { isShowingDigits })

    #expect(receiver.calls.first == .connect("scanned-code"))
    #expect(phase == .showingDigits(sas: "654321"))
  }

  @Test("a second scan while one is under way is ignored")
  func secondScanIsIgnored() async {
    viewModel.onQrScanned("first")
    viewModel.onQrScanned("second")
    #expect(await waitUntil { isShowingDigits })

    #expect(
      receiver.calls.filter { if case .connect = $0 { true } else { false } } == [
        .connect("first")
      ])
    #expect(sessions.receivers.count == 1)
  }

  @Test("a confirmed pairing restores with the session key, then acknowledges and goes home")
  func confirmedPairingRestoresAndGoesHome() async {
    var events = viewModel.events.stream.makeAsyncIterator()

    await scanAndConfirm()
    await finish()

    // The archive was restored with the very bytes the channel carried (a copy, taken at the call).
    #expect(archive.sessionKey == key)
    #expect(receiver.key?.withUnsafeBytes { Array($0) } == [UInt8](repeating: 0, count: 32))
    #expect(setup.callCount == 1)
    #expect(receiver.calls.contains(.sendImported))
    #expect(await events.next() == .goHome)
    #expect(flow.mode == nil)
    #expect(flow.notice == nil)
  }

  @Test(
    "a restore failure ends on Welcome with the failure, as the PIN is gone, and sends no acknowledgement"
  )
  func restoreFailureEndsOnWelcome() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    archive.result = TestBackupArchive.failed(.corrupt)

    await scanAndConfirm()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == .backup(.corrupt))
    #expect(flow.mode == nil)
    #expect(!receiver.calls.contains(.sendImported))
    #expect(setup.callCount == 0)
  }

  @Test("an invalid transfer code keeps the user on the transfer screen with the error")
  func invalidCodeKeepsTheUserOnTheScreen() async {
    receiver.failConnect(with: .unreachable)
    let second = FakeTransferReceiver(timeline: timeline)
    second.setPairing(sas: "111111", key: key)
    sessions.enqueue(second)

    viewModel.onQrScanned("bad")
    #expect(await waitUntil { viewModel.state.error != nil })

    #expect(
      viewModel.state == RestoreTransferUiState(phase: .scanning, error: .transfer(.unreachable)))
    #expect(receiver.calls.contains(.cancel))
    #expect(flow.mode == .fromTransfer)

    viewModel.onQrScanned("good")
    #expect(await waitUntil { isShowingDigits })
    #expect(viewModel.state.error == nil)
  }

  @Test("the old phone leaving after pairing returns to the scanner with the reason")
  func oldPhoneLeavingFailsTheTransfer() async {
    viewModel.onQrScanned("code")
    #expect(await waitUntil { isShowingDigits })

    receiver.emit(.failed(.sasRejected))
    #expect(await waitUntil { viewModel.state.error == .transfer(.sasRejected) })

    #expect(phase == .scanning)
  }

  @Test("cancelling ends the session and leaves no notice")
  func cancellingLeavesNoNotice() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    viewModel.onQrScanned("code")
    #expect(await waitUntil { isShowingDigits })

    viewModel.onCancelClicked()

    #expect(receiver.calls.contains(.cancel))
    #expect(await events.next() == .goWelcome)
    #expect(flow.mode == nil)
    #expect(flow.notice == nil)
  }

  @Test("the old phone is told before this phone opens its session")
  func oldPhoneIsToldFirst() async {
    await scanAndConfirm()
    await finish()

    #expect(timeline.events == ["acknowledged", "session"])
  }

  @Test(
    "an acknowledgement that cannot be sent is tried every two seconds for a minute, then the notice comes before this phone opens"
  )
  func unsentAcknowledgementShowsTheNotice() async {
    receiver.failSendImported(with: .peerClosed)
    var events = viewModel.events.stream.makeAsyncIterator()

    await scanAndConfirm()
    for _ in 1..<RestoreTransferViewModel.acknowledgementAttempts {
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: RestoreTransferViewModel.acknowledgementRetry)
    }
    #expect(await waitUntil { phase == .oldPhoneNotTold })

    #expect(receiver.calls.filter { $0 == .sendImported }.count == 31)
    #expect(
      receiver.calls.contains(.cancel), "the connection the failed tries left open is dropped")
    #expect(setup.callCount == 0, "this phone opens only once the notice was read")
    #expect(viewModel.state.phase == .oldPhoneNotTold)

    viewModel.onOldPhoneNoticeRead()
    await finish()

    #expect(setup.callCount == 1)
    #expect(await events.next() == .goHome)
    #expect(flow.mode == nil)
  }

  @Test("an acknowledgement that goes through on a later try opens this phone with no notice")
  func acknowledgementThatGoesThroughOnARetry() async {
    receiver.failSendImported(with: .peerClosed)
    var events = viewModel.events.stream.makeAsyncIterator()

    await scanAndConfirm()
    #expect(await clock.waitForSleepers(1))
    receiver.failSendImported(with: nil)
    clock.advance(by: RestoreTransferViewModel.acknowledgementRetry)
    await finish()

    #expect(receiver.calls.filter { $0 == .sendImported }.count == 2)
    #expect(setup.callCount == 1)
    #expect(await events.next() == .goHome)
  }

  @Test("the notice is read once: reading it again opens nothing more")
  func noticeReadTwiceOpensOnce() async {
    receiver.failSendImported(with: .peerClosed)
    await scanAndConfirm()
    for _ in 1..<RestoreTransferViewModel.acknowledgementAttempts {
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: RestoreTransferViewModel.acknowledgementRetry)
    }
    #expect(await waitUntil { phase == .oldPhoneNotTold })

    viewModel.onOldPhoneNoticeRead()
    await finish()
    viewModel.onOldPhoneNoticeRead()
    await finish()

    #expect(setup.callCount == 1)
  }

  @Test("a session that does not open after the transfer ends the flow through Welcome")
  func sessionFailureEndsThroughWelcome() async {
    setup.failure = TestFailure("keys")
    var events = viewModel.events.stream.makeAsyncIterator()

    await scanAndConfirm()
    await finish()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == .transfer(.io))
  }

  @Test("the receiving phase follows the bytes that arrive")
  func receivingFollowsTheBytes() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    viewModel.onQrScanned("code")
    #expect(await waitUntil { isShowingDigits })

    receiver.confirm()
    #expect(await waitUntil { archive.calls == 1 })
    receiver.emit(.streaming(bytes: 4_096))

    #expect(await waitUntil { phase == .receiving(bytes: 4_096) })
    gate.open()
    await finish()
  }

  @Test("a code scanned after the flow ended is ignored")
  func codeAfterTheEndIsIgnored() async {
    viewModel.onCancelClicked()

    viewModel.onQrScanned("late")

    #expect(sessions.receivers.isEmpty)
  }
}
