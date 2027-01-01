import NyxDomain
import NyxL10n
import SwiftUI

/// The two entries of a new secret code and the buttons: nyx-android's `SecretCodeForm`, used by
/// `SecretCodeSheet` and by the Settings screen. The entries are masked, take digits only and are
/// kept out of the keyboard's dictionary and autocorrect. `onSubmit` gets both as typed; the Cancel
/// button is left out when `onCancel` is nil.
///
/// The digits stay in this view and are handed to `onSubmit` once; nothing about them is kept with
/// the screen's state.
public struct SecretCodeForm: View {
  @Environment(\.nyxTheme) private var theme
  let error: SecretCodeError?
  let isSaving: Bool
  let onSubmit: (_ code: String, _ repeat: String) -> Void
  let onCancel: (() -> Void)?
  let floatsButtons: Bool

  @State private var code = ""
  @State private var repeated = ""
  @FocusState private var focus: Field?

  private enum Field: Hashable {
    case code
    case repeated
  }

  public init(
    error: SecretCodeError?,
    isSaving: Bool = false,
    onSubmit: @escaping (_ code: String, _ repeat: String) -> Void,
    onCancel: (() -> Void)? = nil,
    floatsButtons: Bool = false
  ) {
    self.error = error
    self.isSaving = isSaving
    self.onSubmit = onSubmit
    self.onCancel = onCancel
    self.floatsButtons = floatsButtons
  }

  var canSubmit: Bool {
    !isSaving && code.utf16.count >= HiddenCodePolicy.minLength && !repeated.isEmpty
  }

  public var body: some View {
    SecretCodeLayout(floatsButtons: floatsButtons) {
      VStack(spacing: NyxDimensions.spacingMedium) {
        VStack(spacing: NyxDimensions.textGap) {
          SecretCodeTitle()
          Text(L10n.string(.secretCodeExplainer))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.contentSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }

        VStack(spacing: NyxDimensions.spacingSmall) {
          SecretCodeField(
            text: $code, placeholder: L10n.string(.secretCodeHintNew), submitLabel: .next
          ) {
            focus = .repeated
          }
          .focused($focus, equals: .code)
          SecretCodeField(
            text: $repeated, placeholder: L10n.string(.secretCodeHintRepeat), submitLabel: .done
          ) {
            if canSubmit { onSubmit(code, repeated) }
          }
          .focused($focus, equals: .repeated)
        }

        SecretCodeStatus(error: error)
      }
    } buttons: {
      CodeButtons(
        confirmText: L10n.string(.secretCodeSave), canConfirm: canSubmit,
        onConfirm: { onSubmit(code, repeated) }, onCancel: onCancel)
    }
    .blocksThirdPartyKeyboards(true)
  }

  /// `text` with its ASCII digits only, at most `HiddenCodePolicy.maxLength` of them.
  static func digits(_ text: String) -> String {
    String(
      text.unicodeScalars.filter { (0x30...0x39).contains($0.value) }.prefix(
        HiddenCodePolicy.maxLength
      ).map(Character.init))
  }
}

/// The form of `SecretCodeEntrySheet`: one entry for the secret code and Cancel and Continue
/// buttons. Nothing says whether the code was right; `onSubmit` gets the digits as typed.
struct SecretCodeEntryForm: View {
  let onSubmit: (_ code: String) -> Void
  let onCancel: () -> Void
  var floatsButtons = false

  @State private var code = ""

  private var canSubmit: Bool { code.utf16.count >= HiddenCodePolicy.minLength }

  var body: some View {
    SecretCodeLayout(floatsButtons: floatsButtons) {
      VStack(spacing: NyxDimensions.spacingMedium) {
        SecretCodeTitle()
        SecretCodeField(
          text: $code, placeholder: L10n.string(.secretCodeHintEnter), submitLabel: .done
        ) {
          if canSubmit { onSubmit(code) }
        }
        SecretCodeStatus(error: nil)
      }
    } buttons: {
      CodeButtons(
        confirmText: L10n.string(.pinEntryContinue), canConfirm: canSubmit,
        onConfirm: { onSubmit(code) }, onCancel: onCancel)
    }
    .blocksThirdPartyKeyboards(true)
  }
}

/// The fields of a secret code form over its buttons: stacked, or with the buttons floating over
/// the fields in a sheet, which scroll under them and are lifted clear of them by the keyboard.
private struct SecretCodeLayout<Fields: View, Buttons: View>: View {
  static var fieldsID: String { "secretCodeFields" }
  let floatsButtons: Bool
  let fields: Fields
  let buttons: Buttons

  init(
    floatsButtons: Bool, @ViewBuilder fields: () -> Fields, @ViewBuilder buttons: () -> Buttons
  ) {
    self.floatsButtons = floatsButtons
    self.fields = fields()
    self.buttons = buttons()
  }

  var body: some View {
    if floatsButtons {
      FloatingBottomScroll(liftedID: Self.fieldsID) {
        fields.id(Self.fieldsID)
      } bottom: {
        buttons.padding(.top, NyxDimensions.sectionGap)
      }
    } else {
      VStack(spacing: NyxDimensions.sectionGap) {
        fields
        buttons
      }
    }
  }
}

private struct SecretCodeTitle: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Text(L10n.string(.secretCodeTitle))
      .nyxTextStyle(NyxTypography.titleLarge)
      .foregroundStyle(theme.colors.content)
      .multilineTextAlignment(.center)
      .accessibilityAddTraits(.isHeader)
  }
}

/// As tall with a message as without, so the buttons stay put.
private struct SecretCodeStatus: View {
  @Environment(\.nyxTheme) private var theme
  let error: SecretCodeError?

  var body: some View {
    ZStack {
      if let error {
        Text(L10n.string(error.messageKey))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.errorText)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
    .accessibilityElement(children: .combine)
  }
}

/// The confirm button, with Cancel under it (left out when `onCancel` is nil).
private struct CodeButtons: View {
  let confirmText: String
  let canConfirm: Bool
  let onConfirm: () -> Void
  let onCancel: (() -> Void)?

  var body: some View {
    ModalButtons(
      primary: confirmText, enabled: canConfirm,
      onPrimary: { if canConfirm { onConfirm() } },
      cancel: onCancel == nil ? nil : L10n.string(.backupActionCancel),
      onCancel: { onCancel?() })
  }
}

/// One masked entry of a secret code, on the system's number pad, digits only and kept out of the
/// keyboard's dictionary and autocorrect.
private struct SecretCodeField: View {
  @Binding var text: String
  let placeholder: String
  let submitLabel: SubmitLabel
  let onSubmit: () -> Void

  var body: some View {
    GlassTextField(
      placeholder: placeholder,
      text: Binding(get: { text }, set: { text = SecretCodeForm.digits($0) }),
      isSecure: true,
      keyboardType: .numberPad,
      capitalization: .never,
      autocorrects: false,
      submitLabel: submitLabel,
      onSubmit: onSubmit)
  }
}

/// The dimmed screen and the bottom sheet that `SecretCodeSheet` and `SecretCodeEntrySheet` share:
/// Cancel closes it, the scrim does not.
private struct SecretCodeDialog<Content: View>: View {
  @Environment(\.nyxTheme) private var theme
  let onDismiss: () -> Void
  let content: Content

  init(onDismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
    self.onDismiss = onDismiss
    self.content = content()
  }

  var body: some View {
    BottomDialog(
      scrimColor: theme.colors.scrim,
      sheetColor: theme.colors.sheetGlassStrong,
      onScrimTap: nil,
      onEscape: onDismiss
    ) {
      content
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.vertical, NyxDimensions.paddingXLarge)
    }
  }
}

/// The sheet that sets the secret code, shown when a hide finds none: nyx-android's
/// `SecretCodeSheet`. The code twice, as four to eight digits, over a dimmed screen that does not
/// close it: Cancel does.
public struct SecretCodeSheet: View {
  let error: SecretCodeError?
  let onSubmit: (_ code: String, _ repeat: String) -> Void
  let onDismiss: () -> Void

  public init(
    error: SecretCodeError?,
    onSubmit: @escaping (_ code: String, _ repeat: String) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.error = error
    self.onSubmit = onSubmit
    self.onDismiss = onDismiss
  }

  public var body: some View {
    SecretCodeDialog(onDismiss: onDismiss) {
      SecretCodeForm(
        error: error, onSubmit: onSubmit, onCancel: onDismiss, floatsButtons: true)
    }
  }
}

/// The sheet that asks for the secret code once, for a hide and for a hidden note to self:
/// nyx-android's `SecretCodeEntrySheet`. Nothing says whether the code was right: `onSubmit` gets
/// the digits as typed and the caller closes the sheet either way.
public struct SecretCodeEntrySheet: View {
  let onSubmit: (_ code: String) -> Void
  let onDismiss: () -> Void

  public init(onSubmit: @escaping (_ code: String) -> Void, onDismiss: @escaping () -> Void) {
    self.onSubmit = onSubmit
    self.onDismiss = onDismiss
  }

  public var body: some View {
    SecretCodeDialog(onDismiss: onDismiss) {
      SecretCodeEntryForm(onSubmit: onSubmit, onCancel: onDismiss, floatsButtons: true)
    }
  }
}

extension View {
  /// The dialogs of a list's selection: the sheet that asks the secret code for a hide (or for a
  /// hidden note to self), the PIN step-up and the sheet that sets a code when a hide finds none,
  /// and the one confirmation of a delete or a close. Nyx-android's `ConversationSelectionDialogs`.
  /// Nothing is drawn while none is up.
  public func conversationSelectionDialogs(_ selection: ConversationSelection) -> some View {
    modifier(ConversationSelectionDialogs(selection: selection))
  }
}

struct ConversationSelectionDialogs: ViewModifier {
  let selection: ConversationSelection

  func body(content: Content) -> some View {
    let state = selection.state
    ZStack {
      content
      switch state.pendingConfirmation {
      case .delete:
        DeleteConfirmationModal(
          isVisible: true,
          itemType: state.count == 1
            ? DeleteConfirmationType(
              conversationType: state.soleType, status: state.soleStatus)
            : .selection,
          count: state.count,
          alsoDelete: state.deleteReachesOtherSide
            ? AlsoDeleteChoice.of(
              count: state.count, type: state.soleType, name: state.soleName)
            : nil,
          successors: state.successors,
          onSuccessorChosen: selection.onSuccessorChosen,
          passesAdminOn: state.passesAdminOn,
          onDeleteConfirmed: { selection.onConfirm(alsoOnOtherSide: $0) },
          onDismiss: selection.onDismissConfirm
        )
      case .closeWhistle:
        CloseWhistleConfirmationModal(
          onConfirm: { selection.onConfirm() }, onDismiss: selection.onDismissConfirm)
      default:
        EmptyView()
      }
      if let name = state.unreachableName {
        UnreachableDeleteModal(
          name: name,
          onTryAgain: selection.onRetryUnreachable,
          onThisPhoneOnly: selection.onDeleteUnreachableLocally,
          onDismiss: selection.onDismissUnreachable)
      }
      if state.isErasing { DeleteProgressOverlay() }
      if state.awaitingMuteDuration {
        MuteDurationSheet(
          onChoose: selection.onMuteDuration, onDismiss: selection.onMuteDismissed)
      }
      if state.awaitingCode {
        SecretCodeEntrySheet(onSubmit: selection.onCode, onDismiss: selection.onCodeDismissed)
      }
      if state.awaitingNewCode {
        SecretCodeSheet(
          error: state.newCodeError,
          onSubmit: selection.onNewCode,
          onDismiss: selection.onNewCodeDismissed
        )
      }
    }
    .pinStepUp(selection.stepUp, subtitle: L10n.string(.secretCodeStepUpSubtitle))
  }
}
