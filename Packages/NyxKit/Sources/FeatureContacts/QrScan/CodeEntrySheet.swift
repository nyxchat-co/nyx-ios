import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// Where a one-time word code is typed or pasted (`docs/protocols/word-codes.md`): the code and an
/// optional note. Nothing leaves the device before "Send"; until then the text is only read locally, so a wrong word or a failed check
/// shows at once and costs no network. nyx-android's `CodeEntrySheet`.
///
/// The text is held in this view only, never in saved state: a code is a bearer token. The fields
/// keep keyboards that learn from what is typed away from them.
struct CodeEntrySheet: View {
  static let maxNote = AppConstants.Invite.maxCodeNote
  static let maxCode = AppConstants.Invite.maxCodeInput
  /// The two fields, which are scrolled clear of the buttons once the keyboard is up.
  static let fieldsID = "codeFields"

  let state: CodeEntryState
  let preview: (String) -> CodeEntryProblem?
  let onSubmit: (_ code: String, _ note: String) -> Void
  let onDismiss: () -> Void

  @State private var code = ""
  @State private var note = ""
  /// The refusal of the last send belongs to the text that was sent.
  @State private var sentWith: String?
  /// What the text reads as, worked out when it changes, not at each redraw: each unknown word is
  /// looked up in the whole list.
  @State private var previewed: CodeEntryProblem?

  private var problem: CodeEntryProblem? {
    (sentWith == code ? state.problem : nil) ?? previewed
  }

  /// Nothing has left the phone while the send still waits for the connection.
  private var canCancel: Bool { !state.isSending || state.isConnecting }

  private var canSend: Bool {
    !state.isSending && !KotlinText.isBlank(code) && problem == nil
  }

  var body: some View {
    BottomSheetModal(
      title: L10n.string(.wordCodeEnter), onDismiss: { if canCancel { onDismiss() } },
      liftedID: Self.fieldsID
    ) {
      VStack(spacing: .ui(12)) {
        GlassTextField(
          placeholder: "",
          text: Binding(get: { code }, set: { code = Self.cut($0, to: Self.maxCode) }),
          label: L10n.string(.wordCodeFieldCode),
          error: problem.map(Self.text), axis: .vertical, lineLimit: 4, minHeight: 72,
          capitalization: .never, autocorrects: false, blocksKeyboards: true)
        GlassTextField(
          placeholder: "",
          text: Binding(get: { note }, set: { note = Self.cut($0, to: Self.maxNote) }),
          label: L10n.string(.wordCodeFieldNote), helper: L10n.string(.wordCodeNoteHint),
          axis: .vertical, lineLimit: 3, blocksKeyboards: true)
      }
      .padding(.horizontal, .ui(24))
      .id(Self.fieldsID)
    } bottom: {
      ModalButtons(
        primary: L10n.string(state.isConnecting ? .connectionStripConnecting : .wordCodeSend),
        icon: .arrowNarrowRight, enabled: canSend,
        onPrimary: {
          sentWith = code
          onSubmit(code, note)
        },
        cancel: L10n.string(.inviteModalCancel), cancelEnabled: canCancel,
        onCancel: onDismiss
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(28))
    }
    .onChange(of: code) { _, text in previewed = preview(text) }
  }

  /// `text` cut to `limit` Unicode scalars: a count that a single odd character cannot stretch.
  static func cut(_ text: String, to limit: Int) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
  }

  static func text(_ problem: CodeEntryProblem) -> String {
    switch problem {
    case .unknownWord(let position): L10n.string(.wordCodeErrorWord, position)
    case .checksum: L10n.string(.wordCodeErrorChecksum)
    case .length: L10n.string(.wordCodeErrorLength)
    case .invalid: L10n.string(.wordCodeErrorInvalid)
    case .rateLimited: L10n.string(.wordCodeErrorRate)
    case .noInternet: L10n.string(.errorNoInternet)
    case .noConnection: L10n.string(.errorNeedsConnection)
    case .failed: L10n.string(.qrScanErrorInviteSendFailed)
    case .mainDeviceAway: L10n.string(.wordCodeErrorMainDevice)
    case .mainOnly: L10n.string(.maximumFromMainDevice)
    }
  }
}
