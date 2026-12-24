import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The sheet that names the contact an invitation is for, which the
/// app-wide modal host draws above every screen: the name's avatar, the field for the name, "<name> wants to connect with you" and what happens next,
/// the error of the last try when there is one, and Cancel and Invite.
///
/// It is `CreateGroupModal`'s shape for a person. The keyboard opens when the field is tapped,
/// and its Done closes the keyboard and invites when Invite would take a tap. Invite is
/// disabled while the code is being generated and while the name is blank. Cancel, a tap on the
/// dimmed screen and VoiceOver's escape gesture call `onCancel`. The modal host keeps the name,
/// the progress and the error, as Android's `GlobalModalManager` does.
struct InviteConnectionModal: View {
  /// White at 0.75: the placeholder and the description.
  static let secondaryAlpha: Float = 0.75

  /// The title: Bricolage Grotesque 24 sp, -1.2 sp, over `bodyLarge`.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The description: Inter 16 sp, over `bodyLarge`.
  static let descriptionStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))

  let contactName: String
  let isLoading: Bool
  let error: L10nKey?
  let errorAttempts: Int?
  let onContactNameChange: (String) -> Void
  let onCancel: () -> Void
  let onInvite: () -> Void

  @FocusState private var isFieldFocused: Bool
  /// No chat exists yet, so the colour comes from an id this view makes for itself.
  @State private var avatarSeed = UUID().uuidString
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: "", onDismiss: onCancel, liftedID: Self.fieldID) {
      VStack(spacing: 0) {
        VStack(spacing: .ui(24)) {
          AvatarImage(
            name: contactName,
            seed: avatarSeed,
            size: NyxDimensions.avatarSizeLarge,
            cornerRadius: NyxDimensions.avatarCornerRadiusListItem
          )

          field
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, .ui(24))
        .padding(.vertical, .ui(20))

        VStack(spacing: 0) {
          Text(Self.title(for: contactName))
            .nyxTextStyle(Self.titleStyle)
            .foregroundStyle(theme.colors.content)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity)

          Text(L10n.string(.inviteModalDescription))
            .nyxTextStyle(Self.descriptionStyle)
            .foregroundStyle(theme.colors.contentSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, NyxDimensions.textGapTight)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, .ui(24))
        .padding(.top, .ui(20))
      }
    } bottom: {
      ModalButtons(
        primary: L10n.string(.inviteModalInvite),
        enabled: Self.canInvite(contactName: contactName, isLoading: isLoading),
        onPrimary: onInvite, cancel: L10n.string(.inviteModalCancel), onCancel: onCancel
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
  }

  /// The field, which is scrolled clear of the buttons once the keyboard is up.
  static let fieldID = "contactName"

  /// The name's field, single line, behind its placeholder while it is empty, with the error of
  /// the last try under it.
  private var field: some View {
    GlassTextField(
      placeholder: L10n.string(.inviteContactNamePlaceholder),
      text: Binding(get: { contactName }, set: { onContactNameChange($0) }),
      error: error.map { Self.errorText($0, attempts: errorAttempts) },
      onSubmit: {
        if Self.canInvite(contactName: contactName, isLoading: isLoading) {
          onInvite()
        }
      },
      focus: $isFieldFocused
    )
    .id(Self.fieldID)
  }

  /// The title with the contact's name isolated, as Android's `unicodeWrap` sets it, so a name
  /// in a script that runs the other way cannot reorder the words around it.
  static func title(for contactName: String) -> String {
    L10n.string(.inviteModalTitle, BidiIsolate.wrap(contactName))
  }

  /// Whether Invite takes a tap, and the keyboard's Done invites: not while the code is being
  /// generated, nor with a blank name. Android's `onDone` checks the name alone, as its
  /// `CreateGroupModal` does (see parity.md, Platform differences, Create group).
  static func canInvite(contactName: String, isLoading: Bool) -> Bool {
    !isLoading && !KotlinText.isBlank(contactName)
  }

  /// The error's text: the attempt count goes into the one message that takes it.
  static func errorText(_ error: L10nKey, attempts: Int?) -> String {
    guard let attempts else { return L10n.string(error) }
    return L10n.string(error, attempts)
  }
}

#Preview("InviteConnectionModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    InviteConnectionModal(
      contactName: "Mark", isLoading: false, error: nil,
      errorAttempts: nil, onContactNameChange: { _ in }, onCancel: {}, onInvite: {})
  }
  .nyxTheme()
}
