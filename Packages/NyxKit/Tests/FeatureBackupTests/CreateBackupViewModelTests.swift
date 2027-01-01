import Foundation
import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureBackup

/// nyx-android's `CreateBackupViewModelTest`.
///
/// Swift strings cannot be wiped in place, so Android's "the array the archive saw is wiped" has no
/// counterpart: the phrase is held as indices and wiped, which `phraseWords` shows, but the
/// canonical string the archive is handed is released, which no test can observe
/// (`docs/parity.md`). The file is made by the screen before the archive and offered by the
/// document picker after it, so `FakeBackupOutput` also records `deliver()`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CreateBackupViewModelTests {
  private let archive = TestBackupArchive()
  private let foreground = RecordingForeground()
  private let workHold = BackupWorkHold()
  private let settings = InMemoryStorageSettings()
  private let scheduler = CountingScheduler()
  private let clock = TestClock()
  private let run: BackupWriteRun
  private let viewModel: CreateBackupViewModel
  // A date the calendar cannot make is the distant past, which no expected file name matches
  private let day =
    Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 22)) ?? .distantPast

  init() {
    run = BackupWriteRun(
      createBackup: CreateBackupUseCase(
        archive: archive, reminder: settings, clock: FixedClock(now: 123_000),
        scheduler: scheduler),
      foreground: foreground, workHold: workHold)
    viewModel = CreateBackupViewModel(
      run: run, wordlist: .bundled, pinStepUp: PinStepUpTesting.stepUp(), clock: clock)
  }

  private var phase: CreateBackupPhase { viewModel.state.phase }

  /// Continue tapped and the PIN typed at the prompt: the phrase is on screen.
  private func showPhrase() async {
    viewModel.onStartClicked()
    await PinStepUpTesting.pass(viewModel.stepUp)
    #expect(await waitUntil { phase == .phrase })
  }

  /// On the confirmation: the asked words, altered by `typing` before they are handed in.
  private func confirm(
    typing typed: ([String]) -> [String] = { $0 }, phoneCalendar: Calendar = .current
  ) {
    guard case .confirm(let positions, _) = phase else {
      Issue.record("the confirmation did not open")
      return
    }
    let words = viewModel.phraseWords
    viewModel.onConfirmClicked(
      typed: typed(positions.map { words[$0 - 1] }), today: day, phoneCalendar: phoneCalendar)
  }

  /// Everything up to the file the picker hands back.
  private func reachFile() async {
    await showPhrase()
    viewModel.onPhraseSaved()
    confirm()
  }

  /// Runs the write to the end and waits for the view model to take what it ended in. `parked` is
  /// 1 when the idle guard of a phrase on screen is left sleeping; the view model's own watch of
  /// the write never ends.
  private func finish(parked: Int = 0) async {
    #expect(await NyxTestSupport.advanceUntilIdle(run))
    #expect(await waitUntil { hasTakenWrite })
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel, parkedJobs: parked + 1))
  }

  private var hasTakenWrite: Bool {
    switch run.state {
    case .idle: if case .working = phase { false } else { true }
    case .working(let bytes): phase == .working(bytes: bytes)
    case .done(let summary): phase == .done(summary)
    case .failed(let failure): phase == .failed(failure)
    }
  }

  /// A write that ended with the phrase back on screen, and its job all the way done.
  private func backToPhrase() async {
    #expect(await waitUntil { phase == .phrase })
    await finish(parked: 1)
  }

  @Test("the right PIN shows a twelve-word phrase of the list and opens no picker")
  func rightPinShowsThePhrase() async {
    await showPhrase()

    let words = viewModel.phraseWords
    #expect(words.count == 12)
    if case .failure = RecoveryWordlist.bundled.parse(words.joined(separator: " ")) {
      Issue.record("the phrase is not a valid one")
    }
    #expect(archive.calls == 0)
    #expect(!workHold.isActive)
  }

  @Test("closing the PIN prompt shows no phrase and writes nothing")
  func closingThePromptShowsNoPhrase() async {
    viewModel.onStartClicked()
    #expect(await waitUntil { viewModel.stepUp.state != nil })

    viewModel.stepUp.dismiss()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()

    #expect(phase == .form)
    #expect(viewModel.phraseWords.isEmpty)
    #expect(archive.calls == 0)
  }

  @Test("saving the phrase asks for three distinct words in order")
  func savingAsksForThreeWords() async {
    await showPhrase()

    viewModel.onPhraseSaved()

    guard case .confirm(let positions, let wrong) = phase else {
      Issue.record("the confirmation did not open")
      return
    }
    #expect(positions.count == 3)
    #expect(positions == positions.sorted())
    #expect(Set(positions).count == 3)
    #expect(positions.allSatisfy { (1...12).contains($0) })
    #expect(!wrong)
  }

  @Test("a wrong word keeps the confirmation, opens no picker and writes nothing")
  func wrongWordBlocks() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    await showPhrase()
    viewModel.onPhraseSaved()

    confirm { typed in [typed[0], "zoo", typed[2]] }
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish(parked: 1)

    guard case .confirm(_, let wrong) = phase else {
      Issue.record("the confirmation did not stay")
      return
    }
    #expect(wrong)
    #expect(archive.calls == 0)
    confirm()
    #expect(await events.next() == .chooseFile(fileName: "nyx-backup-2026-11-22.nyxa"))
  }

  @Test("words typed with capitals and padding open the picker with a dated file name")
  func rightWordsAskForAFile() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    await showPhrase()
    viewModel.onPhraseSaved()

    confirm { $0.map { "  \($0.uppercased()) " } }

    #expect(await events.next() == .chooseFile(fileName: "nyx-backup-2026-11-22.nyxa"))
  }

  @Test("the file is dated in the Gregorian calendar on a phone that counts other years")
  func fileNameCalendar() async {
    var events = viewModel.events.stream.makeAsyncIterator()
    await showPhrase()
    viewModel.onPhraseSaved()
    var persian = Calendar(identifier: .persian)
    persian.timeZone = Calendar.current.timeZone

    confirm(phoneCalendar: persian)

    #expect(await events.next() == .chooseFile(fileName: "nyx-backup-2026-11-22.nyxa"))
  }

  @Test("a file chosen before the words are confirmed writes nothing")
  func fileBeforeConfirmationWritesNothing() async {
    await showPhrase()
    viewModel.onFileChosen(output: FakeBackupOutput())
    viewModel.onPhraseSaved()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish(parked: 1)

    #expect(archive.calls == 0)
  }

  @Test("the backup runs with the canonical phrase and media on by default, then wipes the phrase")
  func backupRunsWithThePhrase() async {
    await reachFile()
    let phrase = viewModel.phraseWords.joined(separator: " ")
    #expect(viewModel.state.includeMedia)

    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()

    #expect(archive.includeMedia == true)
    #expect(archive.passphrase == phrase)
    #expect(phase == .done(TestBackupArchive.summary))
    #expect(viewModel.phraseWords.isEmpty)
    #expect(foreground.calls == ["start sending=true", "stop"])
  }

  @Test("media can be switched off")
  func mediaCanBeSwitchedOff() async {
    viewModel.onIncludeMediaChanged(false)
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()

    #expect(archive.includeMedia == false)
  }

  @Test("a cancelled picker writes nothing and returns to the same phrase")
  func cancelledPickerReturnsToThePhrase() async {
    await reachFile()
    let phrase = viewModel.phraseWords
    viewModel.onFileChoiceCancelled()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish(parked: 1)

    #expect(archive.calls == 0)
    #expect(phase == .phrase)
    #expect(viewModel.phraseWords == phrase)
  }

  @Test("a file that cannot be opened ends in an io failure and still stops the foreground hold")
  func unopenableFileIsAnIoFailure() async {
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput(opensSink: false))
    await finish()

    #expect(phase == .failed(.io()))
    #expect(foreground.calls.last == "stop")
  }

  @Test("a failed backup deletes the partial document and can be tried again with the same phrase")
  func failedBackupCanBeTriedAgain() async {
    archive.result = TestBackupArchive.failed(.io())
    let output = FakeBackupOutput()
    await reachFile()
    let phrase = viewModel.phraseWords
    viewModel.onFileChosen(output: output)
    await finish()
    #expect(phase == .failed(.io()))
    #expect(output.discarded == 1)
    #expect(output.delivered == 0)

    viewModel.onTryAgain()

    #expect(phase == .phrase)
    #expect(viewModel.phraseWords == phrase)
    await finish(parked: 1)
  }

  @Test("a cancelled backup deletes the partial document and returns to the phrase")
  func cancelledBackupDeletesTheFile() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    let output = FakeBackupOutput()
    await reachFile()
    viewModel.onFileChosen(output: output)
    #expect(await waitUntil { archive.calls == 1 })

    viewModel.onCancelClicked()
    await backToPhrase()

    #expect(output.discarded == 1)
    #expect(output.delivered == 0)
    #expect(!workHold.isActive)
  }

  @Test("a saved backup keeps its document and is recorded for the reminder")
  func savedBackupIsKeptAndRecorded() async {
    let output = FakeBackupOutput()
    await reachFile()
    viewModel.onFileChosen(output: output)
    await finish()

    #expect(output.discarded == 0)
    #expect(output.delivered == 1)
    #expect(settings.lastBackup == 123_000)
    #expect(scheduler.refreshes == 1)
  }

  @Test("a picker the user dismisses deletes the document and returns to the phrase")
  func dismissedPickerDeletesTheFile() async {
    let output = FakeBackupOutput()
    output.deliverAnswer = false
    await reachFile()
    viewModel.onFileChosen(output: output)
    await backToPhrase()

    #expect(output.discarded == 1)
    #expect(foreground.calls == ["start sending=true", "stop"])
  }

  @Test("a failed, a cancelled and a dismissed backup are not recorded")
  func unsavedBackupIsNotRecorded() async {
    // A failed one
    archive.result = TestBackupArchive.failed(.io())
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()
    viewModel.onTryAgain()

    // A dismissed picker
    archive.result = .success(TestBackupArchive.summary)
    let dismissed = FakeBackupOutput()
    dismissed.deliverAnswer = false
    viewModel.onPhraseSaved()
    confirm()
    viewModel.onFileChosen(output: dismissed)
    await backToPhrase()

    // A cancelled one
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    viewModel.onPhraseSaved()
    confirm()
    viewModel.onFileChosen(output: FakeBackupOutput())
    #expect(await waitUntil { archive.calls == 3 })
    viewModel.onCancelClicked()
    await backToPhrase()

    #expect(settings.lastBackup == nil)
    #expect(scheduler.refreshes == 0)
  }

  @Test("the app lock is held off while the backup runs and released after")
  func appLockIsHeldWhileRunning() async {
    let timeline = Timeline()
    let hold = workHold
    archive.onCall = { timeline.record("held=\(hold.isActive)") }
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()

    #expect(timeline.events == ["held=true"])
    #expect(!workHold.isActive)
  }

  @Test("the app lock is also held while the picker is up")
  func appLockIsHeldWhilePickerIsUp() async {
    let output = FakeBackupOutput()
    let timeline = Timeline()
    let hold = workHold
    output.onDeliver = { timeline.record("held=\(hold.isActive)") }
    await reachFile()
    viewModel.onFileChosen(output: output)
    await finish()

    #expect(timeline.events == ["held=true"])
  }

  @Test("a phrase left alone is wiped after five minutes, and never holds the app lock")
  func idlePhraseIsWiped() async {
    await showPhrase()
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(5 * 60 - 1))
    await finish(parked: 1)
    #expect(phase == .phrase)

    clock.advance(by: .seconds(1))
    #expect(await waitUntil { phase == .form })
    #expect(viewModel.phraseWords.isEmpty)
    #expect(!workHold.isActive)
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()
    #expect(archive.calls == 0)
  }

  @Test("leaving the screen on the phrase wipes it")
  func leavingTheScreenWipesThePhrase() async {
    await showPhrase()
    #expect(await clock.waitForSleepers(1))

    viewModel.clear()

    #expect(viewModel.phraseWords.isEmpty)
    #expect(await waitUntil { viewModel.runningJobCount == 0 })
    #expect(!workHold.isActive)
  }

  @Test(
    "leaving the screen during a backup, as the app lock does, wipes the phrase but lets the backup finish under its hold"
  )
  func leavingTheScreenDuringABackup() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    let output = FakeBackupOutput()
    await reachFile()
    viewModel.onFileChosen(output: output)
    #expect(await waitUntil { archive.calls == 1 })

    viewModel.clear()

    #expect(viewModel.phraseWords.isEmpty)
    #expect(output.discarded == 0)
    #expect(workHold.isActive)
    #expect(run.hasStateToShow)

    gate.open()
    #expect(await NyxTestSupport.advanceUntilIdle(run))

    #expect(run.state == .done(TestBackupArchive.summary))
    #expect(output.delivered == 1)
    #expect(output.discarded == 0)
    #expect(!workHold.isActive)
    #expect(foreground.calls == ["start sending=true", "stop"])
  }

  @Test("a screen that opens after the lock shows the backup where it is, and then how it ended")
  func aNewScreenShowsTheBackup() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    #expect(await waitUntil { archive.calls == 1 })
    viewModel.clear()

    let reopened = CreateBackupViewModel(
      run: run, wordlist: .bundled, pinStepUp: PinStepUpTesting.stepUp(), clock: clock)
    // The archive reports its progress while the gate holds it, so the bytes it has out are
    // whatever the run saw by the time the screen opens: the screen shows the run's own count.
    #expect(
      await waitUntil {
        if case .working(let bytes) = run.state {
          reopened.state.phase == .working(bytes: bytes)
        } else {
          false
        }
      })

    gate.open()
    #expect(await waitUntil { reopened.state.phase == .done(TestBackupArchive.summary) })
  }

  @Test(
    "a finished backup the user has not seen waits for the next visit; one they have seen is cleared",
    arguments: [(seen: false, hasState: true), (seen: true, hasState: false)])
  func screenGoneClearsOnlyASeenOutcome(seen: Bool, hasState: Bool) async {
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()
    if seen { viewModel.onOutcomeShown() }

    viewModel.clear()

    #expect(run.hasStateToShow == hasState)
  }

  @Test("a backup that runs longer than the idle time is not cut short")
  func longBackupIsNotCutShort() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    #expect(await waitUntil { archive.calls == 1 })

    clock.advance(by: .seconds(10 * 60))
    gate.open()
    await finish()

    #expect(phase == .done(TestBackupArchive.summary))
  }

  @Test("the system taking the background time back fails the backup as interrupted")
  func expiryCancelsTheBackup() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    let output = FakeBackupOutput()
    await reachFile()
    viewModel.onFileChosen(output: output)
    #expect(await waitUntil { archive.calls == 1 })

    foreground.expire()
    await finish()

    #expect(output.discarded == 1)
    #expect(phase == .failed(.interrupted))
  }

  @Test("a second file while one is being written is refused")
  func secondFileIsRefused() async {
    let gate = TestGate()
    archive.onCall = { try? await gate.wait() }
    await reachFile()
    viewModel.onFileChosen(output: FakeBackupOutput())
    #expect(await waitUntil { archive.calls == 1 })

    viewModel.onFileChosen(output: FakeBackupOutput())
    gate.open()
    await finish()

    #expect(archive.calls == 1)
  }

  @Test("every backup asks for the PIN again, and a new phrase")
  func everyBackupAsksAgain() async {
    await reachFile()
    let first = viewModel.phraseWords
    viewModel.onFileChosen(output: FakeBackupOutput())
    await finish()
    #expect(phase == .done(TestBackupArchive.summary))
    viewModel.onTryAgain()
    #expect(phase == .form)

    await showPhrase()

    #expect(viewModel.phraseWords != first)
    await finish(parked: 1)
  }
}
