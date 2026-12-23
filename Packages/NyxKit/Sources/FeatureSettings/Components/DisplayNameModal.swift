import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// The sheet for renaming yourself: one full-width field, Save and Cancel. Cancel, a tap on the
/// dimmed screen and VoiceOver's escape gesture call `onCancel`. The field takes the focus as the
/// sheet opens, and the keyboard's Done saves when Save would take a tap.
struct DisplayNameModal: View {
  let currentName: String
  let draft: String
  let isSaving: Bool
  let errorMessage: String?
  let onDraftChange: (String) -> Void
  let onSave: () -> Void
  let onCancel: () -> Void

  @FocusState private var isFieldFocused: Bool

  /// Whether `draft` may be saved over `currentName`: a name within the limit that differs from
  /// the one now.
  static func canSave(currentName: String, draft: String) -> Bool {
    let name = KotlinText.trim(draft)
    return !name.isEmpty && KotlinText.length(name) <= AppConstants.Validation.maxDisplayNameLength
      && name != currentName
  }

  private var canSave: Bool { !isSaving && Self.canSave(currentName: currentName, draft: draft) }

  private var message: String? {
    if let errorMessage { return errorMessage }
    let tooLong =
      KotlinText.length(KotlinText.trim(draft)) > AppConstants.Validation.maxDisplayNameLength
    return tooLong ? L10n.string(.settingsProfileErrorTooLong) : nil
  }

  var body: some View {
    BottomSheetModal(
      title: L10n.string(.settingsProfileEdit), onDismiss: onCancel, liftedID: Self.fieldID
    ) {
      GlassTextField(
        placeholder: L10n.string(.settingsProfileDisplayNamePlaceholder),
        text: Binding(get: { draft }, set: { onDraftChange($0) }),
        error: message,
        onSubmit: { if canSave { onSave() } },
        focus: $isFieldFocused
      )
      .id(Self.fieldID)
      .disabled(isSaving)
      .padding(.horizontal, .ui(24))
      .padding(.vertical, .ui(20))
    } bottom: {
      ModalButtons(
        primary: L10n.string(.settingsProfileSave), enabled: canSave, onPrimary: onSave,
        cancel: L10n.string(.settingsProfileCancel), onCancel: onCancel
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
    .onAppear { isFieldFocused = true }
    .onChange(of: errorMessage) { _, errorMessage in
      if let errorMessage { PoliteAnnouncement.post(errorMessage) }
    }
  }

  /// The field, which is scrolled clear of the buttons once the keyboard is up.
  static let fieldID = "displayName"
}

#Preview("DisplayNameModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    DisplayNameModal(
      currentName: "Mark Anderson", draft: "Mark Anderson", isSaving: false, errorMessage: nil,
      onDraftChange: { _ in }, onSave: {}, onCancel: {})
  }
  .nyxTheme()
}
