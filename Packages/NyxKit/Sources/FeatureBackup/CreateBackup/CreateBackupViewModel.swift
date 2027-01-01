import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// Where the "Create backup file" screen is.
public enum CreateBackupPhase: Sendable, Equatable {
  /// Choosing whether to include media.
  case form

  /// The recovery phrase is on screen to be written down (`CreateBackupViewModel.phraseWords`).
  case phrase

  /// The user types the words at `positions` (counted from 1) to show the phrase was saved.
  case confirm(positions: [Int], wrong: Bool = false)

  /// Writing the file; `bytes` is how much of the archive is out.
  case working(bytes: Int64)

  case done(BackupSummary)

  case failed(BackupFailure)
}

/// What the "Create backup file" screen shows.
public struct CreateBackupUiState: Sendable, Equatable {
  public var includeMedia: Bool
  public var phase: CreateBackupPhase

  public init(includeMedia: Bool = true, phase: CreateBackupPhase = .form) {
    self.includeMedia = includeMedia
    self.phase = phase
  }
}

/// One-shot request to the screen.
public enum CreateBackupEvent: Sendable, Equatable {
  /// Make the file the archive is written to, named `fileName`, and hand it to `onFileChosen`.
  /// Android opens the system "save as" picker here; the iOS picker exports a file that exists, so
  /// it comes after the archive (`BackupOutput.deliver()`).
  case chooseFile(fileName: String)
}

/// The state machine of "Create backup file": nyx-android's `CreateBackupViewModel`. Form, PIN, a
/// fresh recovery phrase, a check that the user typed three of its words, the file, the write.
///
/// The phrase is made after the PIN and kept as a `RecoveryPhrase` (word indices in memory it owns,
/// never one string) until the backup is saved or the screen is cleared, when it is wiped. It
/// survives a dismissed picker and a failed or cancelled write, because the user has written it
/// down by then. The words the user types arrive as strings the screen owns, which Swift cannot
/// wipe, and the canonical phrase handed to the archive is one too.
///
/// The phrase never holds the app lock off: when the lock comes due the PIN screen replaces this
/// one and the phrase is wiped with it, so a flow left unfinished starts over after the unlock.
/// The write of the file is not this view model's: `BackupWriteRun` owns it and holds the close of
/// the session, so the lock does not cut it off, and the screen that opens after the unlock shows
/// it again. Five minutes after the phrase last came on screen it is wiped and the form returns.
///
/// The archive is written to the file `BackupOutput.open()` makes; once it is complete, the
/// document picker offers it (`BackupOutput.deliver()`), and a file the user does not save leaves
/// no copy behind (`BackupOutput.discard()`). The use case records the backup for the reminder
/// only once the picker says the file went somewhere (`CreateBackupUseCase`).
@MainActor
@Observable
public final class CreateBackupViewModel: BaseViewModel {
  /// How long a phrase may stay on screen with nobody touching it.
  static let phraseIdle = Duration.seconds(5 * 60)

  /// The words the user is asked to type to show the phrase was saved.
  static let confirmWords = 3

  public private(set) var state = CreateBackupUiState()

  @ObservationIgnored public let events = ViewModelEvents<CreateBackupEvent>()

  /// The PIN prompt that stands in front of the phrase; the screen shows it.
  public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let run: BackupWriteRun
  @ObservationIgnored private let wordlist: RecoveryWordlist
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private var random = SystemRandomNumberGenerator()
  @ObservationIgnored private var phrase: RecoveryPhrase?
  /// The user typed the phrase's words right; a file may be written.
  @ObservationIgnored private var confirmed = false
  @ObservationIgnored private var phraseGuard: Task<Void, Never>?

  public init(
    run: BackupWriteRun,
    wordlist: RecoveryWordlist,
    pinStepUp: PinStepUp,
    clock: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.run = run
    self.wordlist = wordlist
    self.clock = clock
    self.stepUp = pinStepUp.prompt()
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
    launchWithErrorHandling { [self] in
      for await write in run.observeState() { adopt(write) }
    }
  }

  /// The words of the phrase on screen, in order; none when there is no phrase.
  public var phraseWords: [String] { phrase?.words ?? [] }

  public func onIncludeMediaChanged(_ include: Bool) {
    state.includeMedia = include
  }

  /// The user tapped Continue. The archive carries every key, so the PIN is asked again before a
  /// phrase exists, however fresh the unlock is. Closing the prompt leaves the form as it was.
  public func onStartClicked() {
    guard case .form = state.phase else { return }
    stepUp.require { [weak self] in
      guard let self else { return }
      phrase = wordlist.newPhrase()
      confirmed = false
      showPhrase()
    }
  }

  /// The user says the phrase is saved: three of its words are asked for.
  public func onPhraseSaved() {
    guard case .phrase = state.phase, let words = phrase?.words else { return }
    let positions = words.indices.map { $0 + 1 }.shuffled(using: &random)
      .prefix(Self.confirmWords).sorted()
    guardPhrase()
    state.phase = .confirm(positions: positions)
  }

  public func onBackToPhrase() {
    confirmed = false
    showPhrase()
  }

  /// The user typed one word per asked position. Right words ask for the file, dated `today`; a
  /// wrong one keeps the screen and says so. The date is Gregorian, as Android names the file, in
  /// the time zone of `phoneCalendar`, whose own count of years stays out of it.
  public func onConfirmClicked(
    typed: [String], today: Date = Date(), phoneCalendar: Calendar = .current
  ) {
    guard case .confirm(let asked, _) = state.phase, let held = phrase else { return }
    let right =
      typed.count == asked.count
      && zip(asked, typed).allSatisfy { held.hasWord(at: $0, typed: $1) }
    if right {
      confirmed = true
      var gregorian = Calendar(identifier: .gregorian)
      gregorian.timeZone = phoneCalendar.timeZone
      let day = gregorian.dateComponents([.year, .month, .day], from: today)
      let fileName = backupFileName(
        year: day.year ?? 1970, month: day.month ?? 1, day: day.day ?? 1)
      events.send(.chooseFile(fileName: fileName))
    } else {
      state.phase = .confirm(positions: asked, wrong: true)
    }
  }

  /// No file was made: nothing is written and the phrase stays on screen.
  public func onFileChoiceCancelled() {
    onBackToPhrase()
  }

  /// The file to write is ready: `output` opens it.
  public func onFileChosen(output: any BackupOutput) {
    guard let held = phrase, confirmed else { return }
    confirmed = false
    phraseGuard?.cancel()
    state.phase = .working(bytes: 0)
    run.start(
      output: output, passphrase: held.canonical(), includeMedia: state.includeMedia)
  }

  /// Stops a running backup; the file is deleted and the phrase comes back.
  public func onCancelClicked() {
    run.cancel()
  }

  /// Back to the phrase after a failure; confirming it and making a file start over.
  public func onTryAgain() {
    run.acknowledge()
    onBackToPhrase()
  }

  /// The screen has shown how the write ended.
  public func onOutcomeShown() {
    run.markSeen()
  }

  public override func onCleared() {
    phrase?.wipe()
    stepUp.dismiss()
    phraseGuard?.cancel()
    run.screenGone()
  }

  /// The write's state, as the screen shows it: a screen that opens after the lock finds the write
  /// still there.
  private func adopt(_ write: BackupWriteState) {
    switch write {
    case .idle:
      if case .working = state.phase { showPhrase() }
    case .working(let bytes):
      state.phase = .working(bytes: bytes)
    case .done(let summary):
      phrase?.wipe()
      phrase = nil
      state.phase = .done(summary)
    case .failed(let failure):
      state.phase = .failed(failure)
    }
  }

  private func showPhrase() {
    guard phrase != nil else {
      state.phase = .form
      return
    }
    state.phase = .phrase
    guardPhrase()
  }

  /// Starts the clock that wipes the phrase if the screen is left alone.
  private func guardPhrase() {
    phraseGuard?.cancel()
    phraseGuard = launchWithErrorHandling { [self] in
      try await clock.sleep(for: Self.phraseIdle)
      phrase?.wipe()
      phrase = nil
      confirmed = false
      state.phase = .form
    }
  }
}
