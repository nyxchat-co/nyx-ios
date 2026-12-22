import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import FeatureBackup

/// Twelve words of the list with a matching checksum: the first BIP-39 test vector.
private let firstVector =
  "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"

/// nyx-android's `RestoreFileViewModelTest`. Swift strings cannot be wiped in place, so Android's
/// "the passphrase array is wiped once the restore ends" has no counterpart (`docs/parity.md`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestoreFileViewModelTests {
  private let archive = TestBackupArchive()
  private let setup = FakeSetupCompletion()
  private let flow = RestoreFlowStore()
  private let foreground = RecordingForeground()
  private let viewModel: RestoreFileViewModel

  init() {
    flow.choose(.fromFile)
    viewModel = RestoreFileViewModel(
      restoreBackup: RestoreBackupUseCase(archive: archive), setupCompletion: setup, flow: flow,
      foreground: foreground, wordlist: .bundled,
      hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))
    viewModel.onFileChosen(FakeBackupInput())
  }

  private static var phrase: String { firstVector }

  @discardableResult
  private func restore(_ typed: String) -> Bool {
    viewModel.onRestoreClicked(typed: typed)
  }

  private func finish(_ viewModel: RestoreFileViewModel? = nil) async {
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel ?? self.viewModel))
  }

  @Test("a wrong passphrase stays on the screen so another can be tried")
  func wrongPassphraseStaysOnTheScreen() async {
    archive.result = TestBackupArchive.failed(.wrongPassphrase)

    restore(Self.phrase)
    await finish()

    #expect(viewModel.state.phase == .passphrase)
    #expect(viewModel.state.wrongPassphrase)
    #expect(flow.notice == nil)
    #expect(setup.callCount == 0)
  }

  @Test("each other failure ends the flow and leaves its own notice for Welcome")
  func otherFailuresEndTheFlow() async {
    let failures: [BackupFailure] = [.corrupt, .newerSchema, .notFreshInstall, .io()]
    for failure in failures {
      let store = RestoreFlowStore()
      store.choose(.fromFile)
      let model = RestoreFileViewModel(
        restoreBackup: RestoreBackupUseCase(
          archive: TestBackupArchive(result: TestBackupArchive.failed(failure))),
        setupCompletion: FakeSetupCompletion(), flow: store, foreground: RecordingForeground(),
        wordlist: .bundled, hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))
      model.onFileChosen(FakeBackupInput())
      var events = model.events.stream.makeAsyncIterator()

      model.onRestoreClicked(typed: Self.phrase)
      await finish(model)

      #expect(await events.next() == .goWelcome)
      #expect(store.notice == .backup(failure))
      #expect(store.mode == nil, "the chosen mode is dropped")
    }
  }

  @Test("a file that cannot be opened is an io failure")
  func unopenableFileIsAnIoFailure() async {
    viewModel.onFileChosen(FakeBackupInput { .unavailable })
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    await finish()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == .backup(.io()))
  }

  @Test("a file that is not an archive is a corrupt backup")
  func notAnArchiveIsCorrupt() async {
    viewModel.onFileChosen(FakeBackupInput { .notAnArchive })

    restore(Self.phrase)
    await finish()

    #expect(flow.notice == .backup(.corrupt))
    #expect(archive.calls == 0)
  }

  @Test("success opens the session, clears the mode and goes home")
  func successGoesHome() async {
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    await finish()

    #expect(setup.callCount == 1)
    #expect(await events.next() == .goHome)
    #expect(flow.mode == nil)
    #expect(flow.notice == nil)
    #expect(archive.passphrase == Self.phrase)
  }

  @Test("a session that does not open after the restore ends the flow as a failed one")
  func sessionFailureEndsTheFlow() async {
    setup.failure = TestFailure("keys")
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    await finish()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == .backup(.io(cause: "TestFailure")))
  }

  @Test(
    "a phrase that is not valid is refused before the file is opened, and says what is wrong",
    arguments: [
      ("", PhraseProblem.wordCount),
      ("abandon abandon", .wordCount),
      (String(repeating: "abandon ", count: 13), .wordCount),
      (firstVector.replacingOccurrences(of: "about", with: "abandom"), .unknownWord(position: 12)),
      (firstVector.replacingOccurrences(of: "about", with: "abandon"), .checksum),
    ])
  func invalidPhraseIsRefused(typed: String, problem: PhraseProblem) async {
    let started = restore(typed)
    await finish()

    #expect(!started)
    #expect(viewModel.state.problem == problem)
    #expect(viewModel.state.phase == .passphrase)
    #expect(archive.calls == 0)
  }

  @Test("an untidy phrase reaches the archive as the canonical one")
  func untidyPhraseIsCanonical() async {
    let untidy =
      "  ABANDON\tabandon abandon abandon\nabandon abandon abandon abandon abandon"
      + " abandon abandon About "

    #expect(restore(untidy))
    await finish()

    #expect(archive.passphrase == Self.phrase)
    #expect(viewModel.state.problem == nil)
  }

  @Test("leaving the screen clears the mode and goes to Welcome")
  func leavingGoesToWelcome() async {
    var events = viewModel.events.stream.makeAsyncIterator()

    viewModel.onCancelClicked()

    #expect(await events.next() == .goWelcome)
    #expect(flow.mode == nil)
  }

  @Test("the choose button asks the screen for the picker")
  func chooseAsksForThePicker() async {
    var events = viewModel.events.stream.makeAsyncIterator()

    viewModel.onChooseFileClicked()

    #expect(await events.next() == .openPicker)
  }

  @Test("warns while the phone has no passcode and never blocks the restore")
  func warnsWithoutPasscode() async {
    func model(_ stub: StubNoParamsSyncUseCase<Bool>) -> RestoreFileViewModel {
      RestoreFileViewModel(
        restoreBackup: RestoreBackupUseCase(archive: archive), setupCompletion: setup, flow: flow,
        foreground: foreground, wordlist: .bundled, hasSecureLockScreenUseCase: stub)
    }
    #expect(!model(StubNoParamsSyncUseCase(true)).showNoScreenLockWarning)
    #expect(model(StubNoParamsSyncUseCase(false)).showNoScreenLockWarning)
    let unreadable = StubNoParamsSyncUseCase(true)
    unreadable.stub(throwing: TestFailure("unreadable"))
    #expect(!model(unreadable).showNoScreenLockWarning)

    let warned = model(StubNoParamsSyncUseCase(false))
    warned.onFileChosen(FakeBackupInput())
    warned.onRestoreClicked(typed: Self.phrase)
    await finish(warned)
    #expect(warned.showNoScreenLockWarning)
    #expect(foreground.calls == ["start sending=false", "stop"])
  }

  @Test("a dismissed picker keeps the screen as it is")
  func dismissedPickerKeepsTheScreen() {
    let fresh = RestoreFileViewModel(
      restoreBackup: RestoreBackupUseCase(archive: archive), setupCompletion: setup, flow: flow,
      foreground: foreground, wordlist: .bundled,
      hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))

    fresh.onFileChosen(nil)

    #expect(fresh.state.phase == .pickFile)
  }

  @Test("the restore runs under the foreground hold and stops it after, on success and on failure")
  func restoreRunsUnderTheForegroundHold() async {
    restore(Self.phrase)
    await finish()
    #expect(foreground.calls == ["start sending=false", "stop"])

    let failing = RecordingForeground()
    let model = RestoreFileViewModel(
      restoreBackup: RestoreBackupUseCase(
        archive: TestBackupArchive(result: TestBackupArchive.failed(.corrupt))),
      setupCompletion: FakeSetupCompletion(), flow: RestoreFlowStore(), foreground: failing,
      wordlist: .bundled, hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))
    model.onFileChosen(FakeBackupInput())
    model.onRestoreClicked(typed: Self.phrase)
    await finish(model)
    #expect(failing.calls == ["start sending=false", "stop"])
  }

  @Test("a restore the background expiry cancelled ends the flow: its writes and the PIN are gone")
  func expiredRestoreEndsTheFlow() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    // What the importer reports for a restore it cancelled and undid.
    archive.result = TestBackupArchive.failed(.io(cause: "CancellationError"))
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    #expect(await waitUntil { archive.calls == 1 })
    foreground.expire()
    await finish()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == .backup(.io(cause: "CancellationError")))
    #expect(flow.mode == nil)
    #expect(setup.callCount == 0)
    #expect(foreground.calls == ["start sending=false", "stop"])
  }

  @Test("a restore that committed as the background expiry came is kept and opens the session")
  func committedRestoreSurvivesTheExpiry() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    #expect(await waitUntil { archive.calls == 1 })
    foreground.expire()
    await finish()

    #expect(setup.callCount == 1)
    #expect(await events.next() == .goHome)
    #expect(flow.notice == nil)
  }

  @Test("the user leaving mid restore routes once and leaves no notice")
  func leavingMidRestoreLeavesNoNotice() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    archive.result = TestBackupArchive.failed(.io(cause: "CancellationError"))
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    #expect(await waitUntil { archive.calls == 1 })
    viewModel.onCancelClicked()
    await finish()

    #expect(await events.next() == .goWelcome)
    #expect(flow.notice == nil)
    #expect(setup.callCount == 0)
  }

  @Test("a restore that committed as the user left goes on to the app, with no Welcome before it")
  func leavingAfterTheCommitGoesHome() async {
    // The archive finishes its restore, and the user's cancel lands while it is still running
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    #expect(await waitUntil { archive.calls == 1 })
    viewModel.onCancelClicked()
    gate.open()
    await finish()

    // The restore stands: the session started, and Home is the only route sent
    #expect(setup.callCount == 1)
    #expect(await events.next() == .goHome)
    #expect(flow.notice == nil)
  }

  @Test("leaving while the file is still opening routes at once, and the open goes on alone")
  func leavingDuringTheOpen() async {
    let release = DispatchSemaphore(value: 0)
    let opening = OSAllocatedUnfairLock(initialState: 0)
    let late = FakeArchiveSource(Data(count: 4))
    viewModel.onFileChosen(
      FakeBackupInput {
        opening.withLock { $0 += 1 }
        release.wait()
        return .opened(late)
      })
    var events = viewModel.events.stream.makeAsyncIterator()

    restore(Self.phrase)
    #expect(await waitUntil { opening.withLock { $0 } == 1 })
    viewModel.onCancelClicked()

    // Welcome is sent while the open is still blocked, and nothing is restored from what it opens
    #expect(await events.next() == .goWelcome)
    release.signal()
    await finish()
    #expect(archive.calls == 0)
    #expect(setup.callCount == 0)
    #expect(flow.notice == nil)
    // The source the open handed over after the cancel is cancelled by the one that dropped it
    #expect(await waitUntil { late.cancelCount == 1 })
  }

  @Test("a source the open hands over before any cancel is restored from, and not cancelled")
  func sourceOfAnOpenThatSettlesFirstIsNotCancelled() async {
    let source = FakeArchiveSource(Data(count: 4))
    viewModel.onFileChosen(FakeBackupInput { .opened(source) })

    restore(Self.phrase)
    await finish()

    #expect(archive.calls == 1)
    #expect(source.cancelCount == 0)
  }

  @Test("the file is opened off the main thread")
  func fileIsOpenedOffTheMainThread() async {
    let openedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    viewModel.onFileChosen(
      FakeBackupInput {
        openedOnMain.withLock { $0 = Thread.isMainThread }
        return .opened(FakeArchiveSource(Data(count: 4)))
      })

    restore(Self.phrase)
    await finish()

    #expect(openedOnMain.withLock { $0 } == false)
    #expect(archive.calls == 1)
  }

  @Test("a second restore while one runs is refused")
  func secondRestoreIsRefused() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }

    restore(Self.phrase)
    #expect(await waitUntil { archive.calls == 1 })
    restore(Self.phrase)
    gate.open()
    await finish()

    #expect(archive.calls == 1)
  }
}
