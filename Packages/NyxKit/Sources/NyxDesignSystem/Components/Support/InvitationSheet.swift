import NyxL10n
import SwiftUI

/// What the controls of an invitation modal do, as `AcceptInvitationModal.kt` and
/// `GroupInviteModal.kt` decide it, apart from the views so the tests can check it.
///
/// - The accept button takes no taps while the accept runs: `GlassButton(enabled = !isLoading)`.
/// - Ignore looks disabled while it runs, and still takes taps: `FlatButton` never passes
///   `enabled` to its Material `Button`, so the tap reaches `onIgnore`, and the caller decides.
/// - A tap on the dimmed screen, or VoiceOver's escape gesture (Android's back press and swipe),
///   counts as Ignore, unless `holdsDismissWhileLoading` and the accept runs: the connection
///   invitation stays up then, as the accept's result belongs on it.
struct InvitationModalActions {
  let isLoading: Bool
  let holdsDismissWhileLoading: Bool
  let onIgnore: () -> Void
  let onAccept: () -> Void
  /// What a dismiss does when it is not Ignore.
  var onDismiss: (() -> Void)?

  /// Whether the accept button takes taps.
  var isAcceptEnabled: Bool { !isLoading }

  /// Whether Ignore looks enabled; it takes taps either way.
  var isIgnoreEnabled: Bool { !isLoading }

  /// Whether a tap outside or the escape gesture calls `onDismiss`, or `onIgnore` without one.
  var dismissIgnores: Bool { !(holdsDismissWhileLoading && isLoading) }

  /// A tap on the dimmed screen or the escape gesture.
  func dismiss() {
    if dismissIgnores { (onDismiss ?? onIgnore)() }
  }

  /// A tap on Ignore.
  func ignore() {
    onIgnore()
  }

  /// A tap on the accept button.
  func accept() {
    if isAcceptEnabled { onAccept() }
  }
}

/// The layout the two invitation modals share, inside a `BottomSheetModal` without a title: the
/// shared avatar over a read-only field, the title, the description, an optional hint and error,
/// and Ignore beside the accept button, the two sharing the row in equal halves.
struct InvitationSheet: View {
  @Environment(\.nyxTheme) private var theme
  /// The read-only field: Bricolage Grotesque 16 at -0.8.
  static let fieldStyle = ComponentTextStyles.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(16),
    letterSpacing: .ui(-0.8))
  /// The title: Bricolage Grotesque 24 at -1.2.
  static let titleStyle = ComponentTextStyles.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The description: Inter 16.
  static let descriptionStyle = ComponentTextStyles.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  /// The hint and the error: Inter 14.
  static let noteStyle = ComponentTextStyles.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(14))

  /// What the initials of the avatar come from.
  let avatarName: String
  /// No chat exists yet, so the colour comes from an id this view makes for itself.
  @State private var avatarSeed = UUID().uuidString
  let field: String
  /// The lines the field takes at most, or nil for as many as it needs.
  let fieldLineLimit: Int?
  let title: String
  let description: String
  let hint: String?
  /// What the requester wrote with a word code: peer text, shown as plain text.
  let note: String?
  let error: String?
  let ignoreLabel: String
  let acceptLabel: String
  let actions: InvitationModalActions

  var body: some View {
    BottomSheetModal(title: "", onDismiss: actions.dismiss) {
      VStack(spacing: .ui(24)) {
        AvatarImage(
          name: avatarName,
          seed: avatarSeed,
          size: NyxDimensions.avatarSizeLarge,
          cornerRadius: NyxDimensions.avatarCornerRadiusListItem
        )

        Text(field)
          .nyxTextStyle(Self.fieldStyle)
          .foregroundStyle(theme.colors.content)
          .lineLimit(fieldLineLimit)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, .ui(16))
          .padding(.vertical, .ui(14))
          .background(
            theme.colors.content.copy(alpha: 0.08),
            in: RoundedRectangle(cornerRadius: .ui(12), style: .circular)
          )
          .overlay(
            RoundedRectangle(cornerRadius: .ui(12), style: .circular)
              .strokeBorder(theme.colors.content.copy(alpha: 0.15).color, lineWidth: 0.5)
          )
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, .ui(24))
      .padding(.vertical, .ui(20))

      if let note {
        Text(verbatim: note)
          .nyxTextStyle(Self.descriptionStyle)
          .foregroundStyle(theme.colors.content)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, .ui(16))
          .padding(.vertical, .ui(14))
          .background(
            theme.colors.content.copy(alpha: 0.08),
            in: RoundedRectangle(cornerRadius: .ui(12), style: .circular)
          )
          .padding(.horizontal, .ui(24))
          .padding(.bottom, .ui(12))
      }

      VStack(spacing: 0) {
        centered(title, style: Self.titleStyle, color: theme.colors.content)
        centered(
          description, style: Self.descriptionStyle, color: theme.colors.contentSecondary
        )
        .padding(.top, NyxDimensions.textGapTight)
        if let hint {
          centered(hint, style: Self.noteStyle, color: theme.colors.content.copy(alpha: 0.6))
            .padding(.top, NyxDimensions.textGap)
        }
        if let error {
          centered(error, style: Self.noteStyle, color: theme.colors.errorText)
            .padding(.top, NyxDimensions.textGap)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, .ui(24))
      .padding(.top, .ui(20))

      // padding(horizontal = 24.dp), padding(bottom = 40.dp)
      ModalButtons(
        primary: acceptLabel, icon: .arrowNarrowRight, enabled: actions.isAcceptEnabled,
        onPrimary: actions.accept, cancel: ignoreLabel, cancelEnabled: actions.isIgnoreEnabled,
        onCancel: actions.ignore
      )
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
  }

  /// A text centred across the sheet, `textAlign = TextAlign.Center` on `fillMaxWidth()`.
  private func centered(_ text: String, style: NyxTextStyle, color: NyxColor) -> some View {
    Text(text)
      .nyxTextStyle(style)
      .foregroundStyle(color)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
  }
}
