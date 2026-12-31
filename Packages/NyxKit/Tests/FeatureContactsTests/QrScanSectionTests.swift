import NyxL10n
import Testing

@testable import FeatureContacts

/// The Scan code tab's answer to the invite modal request under the app lock: Android's lock
/// navigates away, so the modal shows only after the unlock; iOS holds the request while locked.
/// Each case runs the tab's own handler, as its `onChange` calls it, over a view model whose scan
/// flow has asked for the modal.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QrScanSectionTests {
  private let fixture = QrScanFixture()

  @Test("the code entry sheet sends with the plain Send label")
  func codeEntryButtonSaysSend() {
    #expect(L10n.string(.wordCodeSend) == "Send")
  }

  /// The names the app's modals were handed, in order.
  private final class ShownModals {
    var names: [String] = []
  }

  /// Runs the tab's handler for the request as it stands under `isAppLocked`.
  private func follow(
    _ viewModel: QrScanViewModel, isAppLocked: Bool, into shown: ShownModals
  ) {
    QrScanSection.followInviteModalRequest(
      InviteModalRequest(
        isRequested: viewModel.state.showInviteModal, isAppLocked: isAppLocked),
      viewModel: viewModel
    ) { name, _ in shown.names.append(name) }
  }

  @Test("an invite modal asked for while the app is locked shows once, after the unlock")
  func inviteModalWaitsForUnlock() async {
    let viewModel = await fixture.scanThroughAuth()
    let shown = ShownModals()
    #expect(viewModel.state.showInviteModal)

    follow(viewModel, isAppLocked: true, into: shown)

    #expect(shown.names.isEmpty)
    #expect(viewModel.state.showInviteModal)
    #expect(viewModel.state.scannedContactName == "Bojana")

    follow(viewModel, isAppLocked: false, into: shown)

    #expect(shown.names == ["Bojana"])
    #expect(!viewModel.state.showInviteModal)

    // The handover clears the request, a change the tab follows again: nothing more shows.
    follow(viewModel, isAppLocked: false, into: shown)
    follow(viewModel, isAppLocked: true, into: shown)
    follow(viewModel, isAppLocked: false, into: shown)

    #expect(shown.names == ["Bojana"])
  }

  @Test("a request withdrawn while the app is locked shows nothing after the unlock")
  func withdrawnRequestStaysHidden() async {
    let viewModel = await fixture.scanThroughAuth()
    let shown = ShownModals()

    follow(viewModel, isAppLocked: true, into: shown)
    viewModel.onInviteModalDismissed()
    follow(viewModel, isAppLocked: true, into: shown)
    follow(viewModel, isAppLocked: false, into: shown)

    #expect(shown.names.isEmpty)
  }

  @Test("the request raises the modal only when asked for and unlocked")
  func requestTable() {
    #expect(InviteModalRequest(isRequested: true, isAppLocked: false).raisesModal)
    #expect(!InviteModalRequest(isRequested: true, isAppLocked: true).raisesModal)
    #expect(!InviteModalRequest(isRequested: false, isAppLocked: false).raisesModal)
    #expect(!InviteModalRequest(isRequested: false, isAppLocked: true).raisesModal)
  }
}

/// The lines the Scan code tab shows for its errors, and the title of "Add <name>?".
@MainActor
struct InviteLinkTextTests {
  @Test(
    "every scanner error has its own line",
    arguments: [
      (QrScanError.noCamera, L10nKey.errorCameraUnavailable),
      (.cameraCheckFailed, .errorCameraUnavailable),
      (.permissionCheckFailed, .errorCameraInitFailed),
      (.startFailed, .errorCameraInitFailed),
      (.scanFailed, .errorCameraDetectionFailed),
      (.invalidFormat, .qrScanErrorInvalidCode),
      (.validationFailed, .qrScanErrorValidationFailed),
      (.parseFailed, .qrScanErrorParseFailed),
      (.serverDidUnavailable, .qrScanErrorSetupFailed),
      (.didGenerationFailed, .qrScanErrorSetupFailed),
      (.unexpectedState, .qrScanErrorSetupFailed),
      (.authSendFailed, .qrScanErrorSetupFailed),
      (.noInternet, .errorNoInternet),
      (.noConnection, .errorNeedsConnection),
      (.noProfile, .qrGenerateErrorNoProfile),
      (.conversationCreateFailed, .qrScanErrorChatCreateFailed),
      (.invitationSendFailed, .qrScanErrorInviteSendFailed),
      (.linkInvalid, .inviteLinkInvalid),
      (.mainOnly, .maximumFromMainDevice),
    ])
  func errorLines(error: QrScanError, key: L10nKey) {
    #expect(error.messageKey == key)
    #expect(L10n.string(key) != key.rawValue)
  }

  @Test("the code sheet of a linked device at Maximum sends the person to the main device")
  func codeSheetMainOnly() {
    #expect(CodeEntrySheet.text(.mainOnly) == L10n.string(.maximumFromMainDevice))
  }

  @Test("the confirmation's title names the inviter inside an isolate")
  func confirmationTitle() {
    let title = InviteLinkConfirmationModal.title(for: "Bojana")

    #expect(title.contains("\u{2068}Bojana\u{2069}"))
    #expect(title == L10n.string(.inviteLinkConfirmTitle, "\u{2068}Bojana\u{2069}"))
  }
}
