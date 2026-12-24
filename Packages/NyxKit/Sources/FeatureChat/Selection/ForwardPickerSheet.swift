import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The picker a forward asks for: a search over the chats, the recent ones first, a check on
/// each chat picked, an optional comment, and a button that sends to as many chats as are picked.
/// Chats that take no forward (a whistle thread, a closed or pending chat) are not listed.
///
/// A forward is sent as new messages of ours, so the picker says nothing about where they came
/// from; `onForwarded` is called, with the number of chats, once the forward is set going, and the
/// sending itself carries on after the sheet is gone.
struct ForwardPickerSheet: View {
  let viewModel: ForwardPickerViewModel
  let sourceConversationId: String
  let messageIds: [String]
  let onDismiss: () -> Void
  let onForwarded: @MainActor (Int) -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.forwardTitle), onDismiss: onDismiss) {
      ForwardPickerContent(
        state: viewModel.state,
        onQueryChange: viewModel.onQueryChange,
        onCommentChange: viewModel.onCommentChange,
        onToggle: viewModel.toggle,
        onSend: {
          viewModel.send(
            from: sourceConversationId, messageIds: messageIds, onSent: onForwarded)
        })
    }
    .conversationSelectionDialogs(viewModel.selection)
    .task {
      viewModel.onNoteTitleChange(L10n.string(.noteToSelfTitle))
      viewModel.reset()
      await viewModel.follow()
    }
  }
}

/// The search, the chats, the comment and the send button, without the sheet chrome or the view
/// model.
struct ForwardPickerContent: View {
  @Environment(\.nyxTheme) private var theme
  private static let listMaxHeight: CGFloat = .ui(320)
  private static let avatarRadius: CGFloat = .ui(12)
  private static let inset: CGFloat = .ui(8)

  let state: ForwardPickerState
  let onQueryChange: (String) -> Void
  let onCommentChange: (String) -> Void
  let onToggle: (String) -> Void
  let onSend: () -> Void

  var body: some View {
    let sections = state.sections
    VStack(spacing: NyxDimensions.paragraphGap) {
      SearchBar(
        query: state.query, onQueryChange: onQueryChange, onBack: nil,
        placeholder: L10n.string(.forwardSearchHint), isActive: false,
        horizontalPadding: Self.inset)

      // As tall as its rows, up to the cap, as Android's `heightIn(max = 320.dp)`. The comment and
      // Send float over its foot, with no container: the rows scroll under them.
      FloatingBottomScroll(maxHeight: Self.listMaxHeight) {
        LazyVStack(spacing: NyxDimensions.spacingXSmall) {
          if let note = sections.note { row(note) }
          if !sections.recent.isEmpty {
            header(L10n.string(.forwardRecent))
            ForEach(sections.recent, id: \.id) { row($0) }
          }
          if !sections.others.isEmpty {
            if !sections.searching { header(L10n.string(.forwardAllChats)) }
            ForEach(sections.others, id: \.id) { row($0) }
          }
          if sections.note == nil && sections.recent.isEmpty && sections.others.isEmpty {
            Text(L10n.string(.forwardEmpty))
              .nyxTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, Self.inset)
              .padding(.vertical, NyxDimensions.paragraphGap)
          }
        }
      } bottom: {
        VStack(spacing: NyxDimensions.paragraphGap) {
          GlassTextField(
            placeholder: L10n.string(.forwardCommentHint),
            text: Binding(get: { state.comment }, set: { onCommentChange($0) }),
            error: state.error.map { L10n.string($0) },
            axis: .vertical, lineLimit: 3, blocksKeyboards: true
          )

          let count = state.selectedIds.count
          GlassButton(
            count == 0
              ? L10n.string(.messageActionForward) : L10n.plural(.forwardSendTo, count: count),
            size: .medium, fillsWidth: true, enabled: state.canSend, fitsOneLine: true,
            action: onSend)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, NyxDimensions.textGap)
      }
    }
  }

  private func header(_ text: String) -> some View {
    Text(text)
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colors.contentSecondary)
      .accessibilityAddTraits(.isHeader)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Self.inset)
      .padding(.top, NyxDimensions.paragraphGap)
      .padding(.bottom, NyxDimensions.textGap)
  }

  private func row(_ chat: Conversation) -> some View {
    let name = chat.isNoteToSelf ? L10n.string(.noteToSelfTitle) : chat.displayName
    let picked = state.selectedIds.contains { KotlinText.equals($0, chat.id) }
    let toggle = { onToggle(chat.id) }
    return SelectablePickerRow(
      name: name,
      isSelected: picked,
      accessibilityState: L10n.string(
        picked ? .contentDescMemberSelected : .contentDescMemberNotSelected),
      accessibilityAction: L10n.string(
        picked ? .groupMembersPickerDeselect : .groupMembersPickerSelect, name),
      horizontalPadding: Self.inset,
      onToggle: toggle
    ) {
      if chat.isNoteToSelf {
        NoteToSelfAvatar(
          size: NyxDimensions.avatarSizeListItem, cornerRadius: Self.avatarRadius)
      } else {
        AvatarImage(
          name: name, seed: chat.id, imageURL: chat.avatarUrl.flatMap(URL.init(string:)),
          picture: chat.pictureRef, size: NyxDimensions.avatarSizeListItem,
          cornerRadius: Self.avatarRadius,
          contentDescription: nil)
      }
    }
  }
}
