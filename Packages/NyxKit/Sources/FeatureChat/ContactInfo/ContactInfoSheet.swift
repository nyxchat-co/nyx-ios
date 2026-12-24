import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The contact sheet of a direct chat: the contact's name, a small mark when the chat is verified,
/// and an Advanced section with the security code and the verification link: nyx-android's
/// `ContactInfoSheet`. Nothing here asks the user to verify: an unverified chat shows no mark and
/// no warning.
public struct ContactInfoSheet: View {
  /// The groups of five digits a row of the code holds.
  static let groupsPerRow = 4

  /// What "Send verification link" hands to the share sheet.
  static func shareText(forLink link: String) -> String {
    L10n.string(.contactInfoLinkShareText, link)
  }

  let viewModel: ContactInfoViewModel
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var isSharingLink = false
  @FocusState private var isNicknameFocused: Bool

  public init(viewModel: ContactInfoViewModel, onDismiss: @escaping () -> Void) {
    self.viewModel = viewModel
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let state = viewModel.state
    BottomSheetModal(title: state.security?.contactName ?? "", onDismiss: onDismiss) {
      if let security = state.security {
        VStack(alignment: .leading, spacing: 0) {
          nicknameSection(security, state: state)
          if let shows = state.showsMyPicture {
            pictureRow(shows: shows, isWriting: state.isWriting)
          }
          if security.verified { verifiedMark }
          advancedHeader(open: state.advancedOpen)
          if state.advancedOpen { advancedBody(security, isWriting: state.isWriting) }
        }
      }
    }
    // The view model outlives the sheet, so each opening reads the chat again
    .onAppear { viewModel.onOpened() }
    .sheet(isPresented: $isSharingLink) {
      ActivitySheet(
        items: viewModel.state.security.map { [Self.shareText(forLink: $0.link)] } ?? []
      )
      .presentationDetents([.medium, .large])
    }
  }

  private func nicknameSection(_ security: ContactSecurity, state: ContactInfoUiState)
    -> some View
  {
    VStack(alignment: .leading, spacing: NyxDimensions.textGap) {
      HStack(spacing: NyxDimensions.spacingMedium) {
        AvatarImage(
          name: security.contactName, seed: viewModel.conversationId, picture: security.picture,
          size: NyxDimensions.avatarSizeChatHeader, cornerRadius: NyxDimensions.cornerRadiusXLarge,
          contentDescription: nil)
        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(L10n.string(.contactInfoNicknameLabel))
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(theme.colors.contentSecondary)
          if state.isEditingNickname {
            GlassTextField(
              placeholder: security.theirName,
              text: Binding(
                get: { state.nicknameDraft }, set: { viewModel.onNicknameDraftChanged($0) }),
              label: L10n.string(.contactInfoNicknameLabel),
              onSubmit: viewModel.onNicknameSaved,
              focus: $isNicknameFocused
            )
            .disabled(state.isWriting)
          } else {
            Text(security.contactName)
              .nyxTextStyle(NyxTypography.bodyLarge)
              .foregroundStyle(theme.colors.content)
              .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        nicknameControls(editing: state.isEditingNickname)
      }
      if state.isEditingNickname {
        hint(L10n.string(.contactInfoNicknameHint))
      } else if security.nickname != nil {
        hint(L10n.string(.contactInfoTheirName, security.theirName))
        FlatButton(
          L10n.string(.contactInfoNicknameClear), size: .medium, fillsWidth: true,
          enabled: !state.isWriting, fitsOneLine: true
        ) { viewModel.onNicknameCleared() }
      }
    }
    .padding(.horizontal, .ui(8))
    .padding(.bottom, NyxDimensions.paragraphGap)
    .onChange(of: state.isEditingNickname) { _, editing in
      if editing { isNicknameFocused = true }
    }
  }

  @ViewBuilder
  private func nicknameControls(editing: Bool) -> some View {
    if editing {
      HStack(spacing: 0) {
        NyxIconButton(action: viewModel.onNicknameCancelled) {
          NyxIconView(icon: .x, label: L10n.string(.settingsProfileCancel))
            .foregroundStyle(theme.colors.contentSecondary)
        }
        NyxIconButton(action: viewModel.onNicknameSaved) {
          NyxIconView(icon: .check, label: L10n.string(.settingsProfileSave))
            .foregroundStyle(theme.colors.content)
        }
      }
    } else {
      NyxIconButton(action: viewModel.onNicknameEditClicked) {
        NyxIconView(icon: .pencil, label: L10n.string(.settingsProfileEdit))
          .foregroundStyle(theme.colors.contentSecondary)
      }
    }
  }

  private func pictureRow(shows: Bool, isWriting: Bool) -> some View {
    SettingsToggleRow(
      label: L10n.string(.contactInfoShowMyPicture), checked: shows,
      onCheckedChange: viewModel.onShowMyPictureToggled,
      onToggleLabel: L10n.string(.contactInfoShowMyPicture),
      toggleStateDescription: L10n.string(shows ? .backupStateOn : .backupStateOff),
      enabled: !isWriting)
  }

  private var verifiedMark: some View {
    HStack(spacing: .ui(8)) {
      // The words beside the glyph say it
      NyxIconView(icon: .rosetteDiscountCheck, size: .ui(16))
      Text(L10n.string(.contactInfoVerified))
        .nyxTextStyle(NyxTypography.bodyMedium)
    }
    .foregroundStyle(theme.colors.contentSecondary)
    .padding(.horizontal, .ui(8))
    .padding(.vertical, .ui(4))
  }

  private func advancedHeader(open: Bool) -> some View {
    Button(action: { viewModel.onAdvancedToggled() }) {
      HStack {
        Text(L10n.string(.contactInfoAdvanced))
          .nyxTextStyle(NyxTypography.bodyLarge)
        Spacer(minLength: 0)
        NyxIconView(icon: open ? .chevronUp : .chevronDown)
      }
      .foregroundStyle(theme.colors.content)
      .padding(.horizontal, .ui(8))
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityAddTraits(open ? [.isSelected] : [])
  }

  private func advancedBody(_ security: ContactSecurity, isWriting: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(L10n.string(.contactInfoSecurityCode))
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.content)
      digitGrid(security.digitGroups)
        .padding(.top, NyxDimensions.textGap)
      hint(L10n.string(.contactInfoSecurityCodeHint, security.contactName))
        .padding(.top, NyxDimensions.paragraphGap)
      hint(L10n.string(.contactInfoSendLinkHint))
        .padding(.top, NyxDimensions.paragraphGap)
      VStack(spacing: NyxDimensions.buttonGap) {
        if security.verified {
          FlatButton(
            L10n.string(.contactInfoClearVerification),
            size: .medium,
            fillsWidth: true,
            enabled: !isWriting,
            fitsOneLine: true
          ) { viewModel.onClearVerificationClicked() }
        } else {
          GlassButton(
            L10n.string(.contactInfoTheyMatch),
            size: .medium,
            fillsWidth: true,
            enabled: !isWriting,
            icon: nil,
            fitsOneLine: true
          ) { viewModel.onDigitsMatch() }
        }
        FlatButton(
          L10n.string(.contactInfoSendLink),
          size: .medium,
          fillsWidth: true,
          fitsOneLine: true
        ) { isSharingLink = true }
      }
      .padding(.top, NyxDimensions.sectionGap)
    }
    .padding(.horizontal, .ui(8))
  }

  /// The twelve groups of five digits, three rows of four, in a face where every digit is as wide
  /// as the next.
  private func digitGrid(_ groups: [String]) -> some View {
    VStack(spacing: .ui(8)) {
      ForEach(Array(stride(from: 0, to: groups.count, by: Self.groupsPerRow)), id: \.self) {
        start in
        HStack {
          ForEach(groups[start..<min(start + Self.groupsPerRow, groups.count)], id: \.self) {
            group in
            Text(group)
              .nyxMonospacedFont(size: .ui(16), relativeTo: .body)
              .foregroundStyle(theme.colors.content)
              .frame(maxWidth: .infinity)
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(groups.joined(separator: ", "))
  }

  private func hint(_ text: String) -> some View {
    Text(text)
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colors.contentSecondary)
  }
}
