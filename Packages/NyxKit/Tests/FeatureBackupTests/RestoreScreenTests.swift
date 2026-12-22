import FeatureContacts
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureBackup
@testable import NyxDesignSystem

/// The restore screens of onboarding read through their view trees, which `OnboardingUITests`
/// read on the simulator after Welcome's restore choice and the PIN: the file screen's "Choose
/// backup file" button, and the transfer screen's code field of a debug build. Each is driven
/// through its view model over the fakes of NyxTestSupport; no test boots the app.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestoreFileScreenTests {
  private let flow = RestoreFlowStore()
  private let archive = TestBackupArchive()
  private let viewModel: RestoreFileViewModel

  init() {
    flow.choose(.fromFile)
    viewModel = RestoreFileViewModel(
      restoreBackup: RestoreBackupUseCase(archive: archive), setupCompletion: FakeSetupCompletion(),
      flow: flow, foreground: RecordingForeground(), wordlist: .bundled,
      hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))
  }

  private func screen() -> RestoreFileScreen {
    RestoreFileScreen(
      viewModel: viewModel, makeInput: { _ in FakeBackupInput() }, onHome: {}, onWelcome: {})
  }

  @Test("should show the screen's Choose backup file button before any file, and no phrase")
  func choosingComesFirst() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.backupRestoreTitle))
    #expect(try !tree.find(button: L10n.string(.backupRestoreChooseFile)).isDisabled())
    #expect(throws: (any Error).self) {
      try tree.find(button: L10n.string(.backupRestoreAction))
    }
    // The profile steps are past: no biometrics offer on a restore
    #expect(throws: (any Error).self) {
      try tree.find(button: L10n.string(.biometricsMaybeLater))
    }
  }

  @Test("should ask the screen for the document picker when Choose backup file is tapped")
  func chooseFileAsksForThePicker() async throws {
    var events = viewModel.events.stream.makeAsyncIterator()

    try screen().inspect().find(button: L10n.string(.backupRestoreChooseFile)).tap()

    #expect(await events.next() == .openPicker)
  }

  @Test("should ask for the phrase once a file is chosen, and take the choice button away")
  func fileChosenAsksForThePhrase() throws {
    viewModel.onFileChosen(FakeBackupInput())

    let tree = try screen().inspect()
    _ = try tree.find(button: L10n.string(.backupRestoreAction))
    _ = try tree.find(button: L10n.string(.backupRestoreChooseOtherFile))
    #expect(throws: (any Error).self) {
      try tree.find(button: L10n.string(.backupRestoreChooseFile))
    }
  }

  @Test("should say a phrase has 12 words when Restore is tapped with none, and restore nothing")
  func emptyPhraseIsRefused() throws {
    viewModel.onFileChosen(FakeBackupInput())

    try screen().inspect().find(button: L10n.string(.backupRestoreAction)).tap()

    _ = try screen().inspect().find(text: L10n.string(.backupRestoreErrorWordCount))
    #expect(viewModel.state.problem == .wordCount)
    #expect(archive.calls == 0)
  }

  @Test(
    "suggestions are asked for from two letters of the word being typed",
    arguments: [
      ("", []), ("a", []), ("abandon ab", ["able", "about"]), ("abandon ability ", []),
    ] as [(String, [String])])
  func suggestionsNeedTwoLetters(typed: String, offered: [String]) {
    #expect(
      RestoreFileScreen.suggestionWords(for: typed) { _ in ["able", "about"] } == offered)
  }

  @Test(
    "a tap puts the word in place of the one being typed",
    arguments: [
      ("ab", "able "), ("abandon ab", "abandon able "), ("abandon\nab", "abandon\nable "),
    ])
  func tapCompletesTheLastWord(typed: String, completed: String) {
    #expect(RestoreFileScreen.completing(typed, with: "able") == completed)
  }

  @Test("should leave for Welcome with nothing carried when Back is tapped")
  func backLeavesForWelcome() async throws {
    var events = viewModel.events.stream.makeAsyncIterator()
    let back = try screen().inspect().find(
      ViewType.Button.self,
      where: { button in
        (try? button.labelView().find(
          NyxIconView.self,
          where: { try $0.actualView().label == L10n.string(.settingsContentDescBack) }
        )) != nil
      })

    try back.tap()

    #expect(await events.next() == .goWelcome)
    #expect(flow.mode == nil)
  }

  @Test("should have no bar and no edge swipe of its own")
  func noBarAndNoEdgeSwipe() throws {
    let scaffold = try screen().inspect().find(ViewType.ScrollView.self).parent().parent().vStack()

    #expect(try scaffold.navigationBarBackButtonHidden())
    #expect(try scaffold.navigationBarHidden())
  }
}

/// The transfer screen of the new phone: the code field a debug build draws in place of the
/// camera, which the simulator lacks.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestoreTransferScreenTests {
  private let timeline = Timeline()
  private let receiver: FakeTransferReceiver
  private let sessions = FakeTransferSessions()
  private let flow = RestoreFlowStore()
  private let viewModel: RestoreTransferViewModel
  private let camera = FakeQrCodeCamera()

  init() {
    receiver = FakeTransferReceiver(timeline: timeline)
    receiver.setPairing(sas: "654321", key: [UInt8](repeating: 9, count: 32))
    sessions.enqueue(receiver)
    flow.choose(.fromTransfer)
    viewModel = RestoreTransferViewModel(
      sessions: sessions,
      restoreFromTransfer: RestoreFromTransferUseCase(archive: TestBackupArchive()),
      setupCompletion: FakeSetupCompletion(), flow: flow,
      hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true))
  }

  private func screen() -> RestoreTransferScreen {
    RestoreTransferScreen(
      viewModel: viewModel, camera: camera, onHome: {}, onWelcome: {})
  }

  @Test("should show the scan hint and a way to cancel while it waits for a code")
  func scanning() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.transferReceiveTitle))
    _ = try tree.find(text: L10n.string(.transferReceiveScanHint))
    // The way to cancel is the back arrow of the screen
    _ = try tree.find(
      NyxIconView.self,
      where: { try $0.actualView().label == L10n.string(.settingsContentDescBack) })
  }

  #if DEBUG
    @Test("should draw the paste field and its button in a debug build, tagged for the UI test")
    func debugBuildHasThePasteField() throws {
      let tree = try screen().inspect()

      _ = try tree.find(
        ViewType.TextField.self,
        where: { try $0.accessibilityIdentifier() == NyxTestTags.transferPasteCode })
      let use = try tree.find(button: "Use code")
      #expect(!use.isDisabled())
    }

    @Test("should start the transfer from the field's text when Use code is tapped")
    func useCodeStartsTheTransfer() throws {
      // The field is a screen-owned `@State`, which an unhosted view tree cannot type into, so the
      // tap hands over the empty field: the wiring from the button to the transfer is what the
      // transfer's own tests (`RestoreTransferViewModelTests`) take a code through.
      let view = screen()
      #expect(viewModel.state.phase == .scanning)

      try view.inspect().find(button: "Use code").tap()

      #expect(viewModel.state.phase == .connecting)
      #expect(sessions.receivers.count == 1)
    }
  #else
    @Test("should draw no paste field in a release build")
    func releaseBuildHasNoPasteField() throws {
      let tree = try screen().inspect()

      #expect(throws: (any Error).self) {
        try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.transferPasteCode)
      }
      #expect(throws: (any Error).self) {
        try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.transferUseCode)
      }
    }
  #endif

  @Test("should show the six digits for the old phone to read, with a way to cancel")
  func digitsShowForTheOldPhone() async throws {
    viewModel.onQrScanned("scanned-code")
    #expect(await waitUntil { viewModel.state.phase == .showingDigits(sas: "654321") })

    let tree = try screen().inspect()
    _ = try tree.find(text: "654321")
    _ = try tree.find(text: L10n.string(.transferReceiveDigitsInstruction))
    _ = try tree.find(
      NyxIconView.self,
      where: { try $0.actualView().label == L10n.string(.settingsContentDescBack) })
  }
}

/// Settings' "Create backup file" screen, which `SettingsUITests` opened and read for its "Choose
/// where to save" button.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CreateBackupScreenTests {
  private let viewModel: CreateBackupViewModel
  private let backs = Recorder<Void>()

  init() {
    let run = BackupWriteRun(
      createBackup: CreateBackupUseCase(
        archive: TestBackupArchive(), reminder: InMemoryStorageSettings(),
        clock: FixedClock(now: 123_000), scheduler: CountingScheduler()),
      foreground: RecordingForeground(), workHold: BackupWorkHold())
    viewModel = CreateBackupViewModel(
      run: run, wordlist: .bundled, pinStepUp: PinStepUpTesting.stepUp())
  }

  private func screen() -> CreateBackupScreen {
    CreateBackupScreen(
      viewModel: viewModel, makeOutput: { _ in FakeBackupOutput() }, onBack: { backs.append(()) })
  }

  @Test("should open on the form: the title, the media switch and Continue")
  func opensOnTheForm() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.backupCreateTitle))
    _ = try tree.find(text: L10n.string(.backupCreateIncludeMedia))
    #expect(try !tree.find(button: L10n.string(.backupCreateStart)).isDisabled())
  }

  @Test("should ask for the PIN when Continue is tapped, and make no phrase before it")
  func continueAsksForThePin() async throws {
    try screen().inspect().find(button: L10n.string(.backupCreateStart)).tap()

    #expect(await waitUntil { viewModel.stepUp.state != nil })
    #expect(viewModel.state.phase == .form)
  }

  @Test(
    "the screen stays on from the phrase to the end of the write, and no longer",
    arguments: [
      (CreateBackupPhase.form, false), (.phrase, true), (.confirm(positions: [1, 2, 3]), true),
      (.working(bytes: 0), true), (.done(TestBackupArchive.summary), false),
      (.failed(.io()), false),
    ])
  func screenStaysOnWithThePhrase(phase: CreateBackupPhase, keepsOn: Bool) {
    #expect(CreateBackupScreen.keepsScreenOn(phase) == keepsOn)
  }

  @Test("should go back when the arrow is tapped")
  func backGoesBack() throws {
    let back = try screen().inspect().find(
      ViewType.Button.self,
      where: { button in
        (try? button.labelView().find(
          NyxIconView.self,
          where: { try $0.actualView().label == L10n.string(.settingsContentDescBack) }
        )) != nil
      })

    try back.tap()

    #expect(backs.values.count == 1)
  }
}
