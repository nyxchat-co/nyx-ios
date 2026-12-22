import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import SwiftUI

/// A warning Send waits on in a whistle thread (`docs/protocols/attachments.md`): the photo warning
/// before the first photo the source sends there, with Cancel and Continue, or the sheet before a
/// document, which names it, says what survives inside it and offers "Keep the original name", with
/// Cancel and Send.
///
/// Drawn as the export confirmation is, which asks the same kind of question: the scrim dismisses,
/// so only the button can mean "go ahead", and staying is the quieter button on the start side.
/// Dismissing sends nothing.
///
/// The confirm button turns on `WhistleConfirmArming.armDelay` after the sheet shows, and again
/// after each change of `stepKey`, so every warning is on screen before it can be confirmed
///. Cancel is on from the start.
///
/// - Parameters:
///   - documentName: the provider's name of the document the sheet is for, or nil when it names
///     nothing; unused by the photo warning.
///   - keepOriginalName: the document sheet's choice, off by default.
///   - stepKey: which warning of the Send this is, different for each one in a row; the name
///     choice changing keeps it, so turning the switch leaves Send on.
struct WhistleAttachmentWarningModal: View {
  let warning: WhistleAttachmentWarning
  let onConfirm: () -> Void
  let onDismiss: () -> Void
  var documentName: String?
  var keepOriginalName = false
  var onKeepOriginalNameChange: (Bool) -> Void = { _ in }
  var stepKey: Int?

  @State private var arming = WhistleConfirmArming()

  var body: some View {
    WhistleAttachmentWarningContent(
      warning: warning, onConfirm: onConfirm, onDismiss: onDismiss, documentName: documentName,
      keepOriginalName: keepOriginalName, onKeepOriginalNameChange: onKeepOriginalNameChange,
      confirmEnabled: arming.armed
    )
    .task(id: stepKey) { await arming.arm(for: stepKey) }
  }
}

/// Holds a warning's confirm button off for `armDelay` after the warning shows, and again after
/// each change of its step: nyx-android's `remember(stepKey)` and `LaunchedEffect(stepKey)`. The
/// warnings of one Send follow each other in the same place, so without it the second tap of a
/// double tap would confirm a warning that was on screen for a frame.
@MainActor
@Observable
final class WhistleConfirmArming {
  /// How long a warning's confirm button stays off after the warning shows:
  /// `WHISTLE_CONFIRM_ARM_MS`.
  static let armDelay = Duration.milliseconds(500)

  /// Whether the confirm button is on.
  private(set) var armed = false

  @ObservationIgnored private var step: Int??
  @ObservationIgnored private let clock: any Clock<Duration>

  init(clock: any Clock<Duration> = ContinuousClock()) {
    self.clock = clock
  }

  /// The warning of `stepKey` shows: the button goes off at once, and on after `armDelay` unless
  /// the step changes or the warning goes first.
  func arm(for stepKey: Int?) async {
    if step != .some(stepKey) {
      step = .some(stepKey)
      armed = false
    }
    do {
      try await clock.sleep(for: Self.armDelay)
    } catch {
      return
    }
    if step == .some(stepKey) { armed = true }
  }
}

/// The sheet of the warning, its buttons' state given: nyx-android's
/// `WhistleAttachmentWarningContent`. A document's sheet names the document first, so a selection
/// of several reads apart, and adds the "Keep the original name" switch under the warning; its
/// button is Send. The photo warning has the warning alone, and Continue. A voice note's warning is
/// shown on its chip instead and never asks.
struct WhistleAttachmentWarningContent: View {
  let warning: WhistleAttachmentWarning
  let onConfirm: () -> Void
  let onDismiss: () -> Void
  var documentName: String?
  var keepOriginalName = false
  var onKeepOriginalNameChange: (Bool) -> Void = { _ in }
  var confirmEnabled = true

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let model = WhistleWarningSheetModel(
      warning: warning, documentName: documentName, keepOriginalName: keepOriginalName)
    let scheme = theme.colorScheme

    WhistleConfirmationDialog(
      cancelText: model.cancelText,
      confirmText: model.confirmText,
      confirmEnabled: confirmEnabled,
      onConfirm: onConfirm,
      onDismiss: onDismiss
    ) {
      if let nameLine = model.nameLine {
        Text(nameLine)
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity)
      }

      Text(model.warningText)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(scheme.onSurface)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)

      if let editHint = model.editHint {
        Text(editHint)
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
      }

      if let row = model.keepNameRow {
        SettingsToggleRow(
          label: row.label,
          checked: row.checked,
          onCheckedChange: onKeepOriginalNameChange,
          onToggleLabel: row.label,
          toggleStateDescription: row.stateDescription,
          supportingText: row.supportingText)
      }
    }
  }
}

/// What the warning sheet says, without the views.
struct WhistleWarningSheetModel: Equatable {
  /// The "Keep the original name" row of a document's sheet.
  struct KeepNameRow: Equatable {
    let label: String
    let checked: Bool
    let stateDescription: String
    let supportingText: String
  }

  /// The document's name, or what it is when the provider names nothing; nil for the photo
  /// warning.
  let nameLine: String?
  let warningText: String
  /// What the photo warning adds: the photo can be blurred before it is sent (A13).
  let editHint: String?
  let keepNameRow: KeepNameRow?
  let cancelText: String
  /// Send for a document, Continue otherwise.
  let confirmText: String

  init(warning: WhistleAttachmentWarning, documentName: String?, keepOriginalName: Bool) {
    let isDocument = warning == .document
    nameLine =
      isDocument
      ? (documentName.flatMap { KotlinText.isBlank($0) ? nil : $0 }
        ?? L10n.string(.attachmentPreviewFile))
      : nil
    warningText = L10n.string(whistleAttachmentWarningText(warning))
    editHint = warning == .photo ? L10n.string(.attachmentWhistleWarningEditHint) : nil
    keepNameRow =
      isDocument
      ? KeepNameRow(
        label: L10n.string(.attachmentWhistleKeepName),
        checked: keepOriginalName,
        stateDescription: L10n.string(
          keepOriginalName
            ? .attachmentWhistleKeepNameStateOn : .attachmentWhistleKeepNameStateOff),
        supportingText: L10n.string(.attachmentWhistleKeepNameSupporting))
      : nil
    cancelText = L10n.string(.attachmentWhistleWarningCancel)
    confirmText = L10n.string(
      isDocument ? .attachmentWhistleWarningSend : .attachmentWhistleWarningContinue)
  }
}

#Preview("WhistleAttachmentWarningContent") {
  WhistleAttachmentWarningContent(
    warning: .document, onConfirm: {}, onDismiss: {}, documentName: "minutes.docx"
  )
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
