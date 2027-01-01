import NyxDesignSystem
import NyxDomain
import NyxL10n
import PhotosUI
import SwiftUI

/// One row of the member sheet as it is drawn: the name shown, and the spoken label of its remove
/// action when it carries one.
struct GroupMemberRowModel: Hashable, Identifiable {
  var groupDid: String
  /// The member's name, or "You" for our own row.
  var displayName: String
  /// What the initials of the avatar come from: the name, or the group DID for a member with none.
  var avatarName: String
  /// What colours the avatar (`GroupMemberUi.avatarSeed`).
  var avatarSeed: String
  /// The picture of the contact the member is, nil for a letter avatar.
  var picture: AttachmentImageRef?
  /// "Remove <name> from the group" for a member the creator can remove; nil for every other row.
  var removeLabel: String?

  var id: String { groupDid }

  /// The rows of `members`, in order. A member carries the remove action only when the screen
  /// takes removals (`canRemove`) and the member is one the creator can remove
  /// (`GroupMemberUi.canRemove`, `docs/protocols/groups.md`, "Leaving and removal").
  static func rows(_ members: [GroupMemberUi], canRemove: Bool) -> [GroupMemberRowModel] {
    members.map { member in
      let displayName = member.isSelf ? L10n.string(.chatMessageSenderYou) : member.name
      return GroupMemberRowModel(
        groupDid: member.groupDid,
        displayName: displayName,
        avatarName: KotlinText.isBlank(member.name) ? member.groupDid : member.name,
        avatarSeed: member.avatarSeed,
        picture: member.picture,
        removeLabel: canRemove && member.canRemove
          ? L10n.string(.groupRemoveMemberAction, displayName) : nil)
    }
  }
}

/// Member list for a group chat, opened by tapping the chat header.
///
/// Also the entry point for inviting more people, which is why "Add members" lives at the bottom
/// of the list rather than in the overflow menu. Without `onAddMembersClick` the row is left out:
/// nobody can be invited into a group we left.
///
/// A member the group's creator can remove (`GroupMemberUi.canRemove`) carries a remove action,
/// which hands the member's group DID to `onRemoveMemberClick` (`docs/protocols/groups.md`,
/// "Leaving and removal"). Nobody else's list carries it. The same holds for the group name row,
/// which edits the name in place and hands the new one to `onRenameGroup`: only the creator's sheet
/// is given it.
///
/// With `hasNoAdmin` the sheet says that the group has none, and `onNewGroupWithSameMembers` offers a
/// new group instead.
struct GroupMembersSheet: View {
  /// The id of the group, which colours its generated avatar.
  let groupId: String
  let members: [GroupMemberUi]
  let onDismiss: () -> Void
  let onAddMembersClick: (() -> Void)?
  var onRemoveMemberClick: ((String) -> Void)?
  var groupName = ""
  var onRenameGroup: ((String) -> Void)?
  var groupPicture: AttachmentImageRef?
  var onGroupPicture: ((Data) -> Void)?
  var onRemoveGroupPicture: (() -> Void)?
  var hasNoAdmin = false
  var onNewGroupWithSameMembers: (() -> Void)?

  var body: some View {
    BottomSheetModal(title: L10n.string(.groupMembersTitle), onDismiss: onDismiss, scrolls: false) {
      GroupMembersSheetContent(
        groupId: groupId, members: members, onAddMembersClick: onAddMembersClick,
        onRemoveMemberClick: onRemoveMemberClick, groupName: groupName,
        onRenameGroup: onRenameGroup, groupPicture: groupPicture, onGroupPicture: onGroupPicture,
        onRemoveGroupPicture: onRemoveGroupPicture, hasNoAdmin: hasNoAdmin,
        onNewGroupWithSameMembers: onNewGroupWithSameMembers)
    }
  }
}

/// The list and its footer action, without the sheet chrome: the previewable half.
struct GroupMembersSheetContent: View {
  let groupId: String
  let members: [GroupMemberUi]
  let onAddMembersClick: (() -> Void)?
  var onRemoveMemberClick: ((String) -> Void)?
  var groupName = ""
  var onRenameGroup: ((String) -> Void)?
  var groupPicture: AttachmentImageRef?
  var onGroupPicture: ((Data) -> Void)?
  var onRemoveGroupPicture: (() -> Void)?
  var hasNoAdmin = false
  var onNewGroupWithSameMembers: (() -> Void)?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if hasNoAdmin {
        Text(L10n.string(.groupNoAdmin))
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: 0.6))
          .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
          .padding(.vertical, NyxDimensions.spacingSmall)
      }
      if let onRenameGroup {
        GroupNameRow(name: groupName, onRename: onRenameGroup)
      }
      if let onGroupPicture, let onRemoveGroupPicture {
        GroupPictureRow(
          name: groupName, seed: groupId, picture: groupPicture, onChosen: onGroupPicture,
          onRemove: onRemoveGroupPicture)
      }

      if members.isEmpty {
        Text(L10n.string(.groupMembersSheetEmpty))
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: 0.6))
          .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
          .padding(.vertical, NyxDimensions.listItemVerticalPadding)
      } else {
        // Capped and scrollable: the sheet itself does not scroll, so a large group would
        // otherwise push the title and "Add members" past the edge of the screen. The list gives
        // up height before "Add members" does, which a phone turned sideways needs.
        ShrinkingScroll(maxHeight: NyxDimensions.sheetListMaxHeight) {
          VStack(spacing: 0) {
            ForEach(GroupMemberRowModel.rows(members, canRemove: onRemoveMemberClick != nil)) {
              row in
              MemberRow(row: row) { onRemoveMemberClick?(row.groupDid) }
            }
          }
        }
      }

      if let onAddMembersClick {
        ActionRow(label: L10n.string(.groupMembersAdd), onClick: onAddMembersClick)
      }
      if let onNewGroupWithSameMembers {
        ActionRow(label: L10n.string(.groupSameMembers), onClick: onNewGroupWithSameMembers)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The group's name under its label; a tap turns it into a field, and Done hands a name that is not
/// blank to `onRename`.
private struct GroupNameRow: View {
  let name: String
  let onRename: (String) -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var isEditing = false
  @State private var draft = ""

  var body: some View {
    let label = L10n.string(.groupEditName)
    if isEditing {
      GlassTextField(
        placeholder: label,
        text: $draft,
        label: label,
        submitLabel: .done,
        onSubmit: {
          isEditing = false
          if !KotlinText.isBlank(draft) { onRename(draft) }
        }
      )
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
    } else {
      Button {
        draft = name
        isEditing = true
      } label: {
        VStack(alignment: .leading, spacing: 0) {
          Text(label)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: 0.6))
          Text(name)
            .nyxTextStyle(NyxTypography.titleMedium)
            .foregroundStyle(theme.colorScheme.onSurface)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.vertical, NyxDimensions.spacingSmall)
        .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityAddTraits(.isButton)
    }
  }
}

/// The group's picture beside its label; a tap offers a new one from the photo picker, and its
/// removal when there is one.
private struct GroupPictureRow: View {
  let name: String
  let seed: String
  let picture: AttachmentImageRef?
  let onChosen: (Data) -> Void
  let onRemove: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var isChoosing = false
  @State private var isPicking = false
  @State private var photo: PhotosPickerItem?

  var body: some View {
    Button {
      isChoosing = true
    } label: {
      HStack(spacing: NyxDimensions.listItemSpacing) {
        AvatarImage(
          name: name, seed: seed, picture: picture, size: NyxDimensions.avatarSizeChatHeader,
          cornerRadius: NyxDimensions.cornerRadiusXLarge, contentDescription: nil)
        Text(L10n.string(.groupEditPicture))
          .nyxTextStyle(NyxTypography.titleMedium)
          .foregroundStyle(theme.colorScheme.onSurface)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: NyxDimensions.minTouchTarget)
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .confirmationDialog(
      L10n.string(.groupEditPicture), isPresented: $isChoosing, titleVisibility: .hidden
    ) {
      Button(L10n.string(.groupEditPicture)) { isPicking = true }
      if picture != nil {
        Button(L10n.string(.groupRemovePicture), role: .destructive, action: onRemove)
      }
    }
    .photosPicker(isPresented: $isPicking, selection: $photo, matching: .images)
    .onChange(of: photo) { _, item in
      guard let item else { return }
      photo = nil
      Task {
        if let bytes = try? await item.loadTransferable(type: Data.self) { onChosen(bytes) }
      }
    }
  }
}

/// One member: avatar and name, and the remove action when the row carries one.
private struct MemberRow: View {
  let row: GroupMemberRowModel
  let onRemoveClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.listItemSpacing) {
      AvatarImage(
        name: row.avatarName,
        seed: row.avatarSeed,
        picture: row.picture,
        size: NyxDimensions.avatarSizeChatHeader,
        cornerRadius: NyxDimensions.cornerRadiusXLarge,
        // The name beside it is the accessible label for this row
        contentDescription: nil)

      Text(row.displayName)
        .nyxTextStyle(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onSurface)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)

      if let removeLabel = row.removeLabel {
        // The icon button keeps the 48 point touch target; the label names the member it removes
        NyxIconButton(action: onRemoveClick) {
          NyxIconView(icon: .userMinus, label: removeLabel)
            .foregroundStyle(theme.colorScheme.onSurface)
        }
      }
    }
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }
}

/// A thing to do with the people of the group, under their list.
private struct ActionRow: View {
  let label: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.listItemSpacing) {
        NyxIconView(icon: .userPlus)
        Text(label)
          .nyxTextStyle(NyxTypography.titleMedium)
        Spacer(minLength: 0)
      }
      .foregroundStyle(theme.colorScheme.onSurface)
      .frame(minHeight: NyxDimensions.minTouchTarget)
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
  }
}

#Preview("GroupMembersSheet") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    GroupMembersSheet(
      groupId: "group-1",
      members: [
        GroupMemberUi(groupDid: "did:peer:me", name: "Me", isSelf: true),
        GroupMemberUi(groupDid: "did:peer:alice", name: "Alice", isSelf: false, canRemove: true),
        GroupMemberUi(groupDid: "did:peer:bob", name: "Bob", isSelf: false, canRemove: true),
      ],
      onDismiss: {}, onAddMembersClick: {}, onRemoveMemberClick: { _ in })
  }
  .nyxTheme()
}
