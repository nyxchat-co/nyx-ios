import NyxDesignSystem
import NyxDomain
import SwiftUI

/// What a chat screen needs to select messages and act on them: the selection itself and the
/// forward picker it opens. The composition root builds one for each chat it shows; a screen
/// without one does not select.
public final class ChatSelection {
  let messages: MessageSelectionViewModel
  let forwardPicker: ForwardPickerViewModel

  @MainActor
  public init(
    conversationId: String, deleteMessages: DeleteMessagesUseCase,
    getConversations: GetConversationsUseCase, forwardMessages: ForwardMessagesUseCase,
    openNoteToSelf: OpenNoteToSelfUseCase, selection: ConversationSelection,
    observeChatSetup: ObserveChatSetupUseCase
  ) {
    messages = MessageSelectionViewModel(
      conversationId: conversationId, deleteMessages: deleteMessages)
    forwardPicker = ForwardPickerViewModel(
      getConversations: getConversations, openNoteToSelf: openNoteToSelf,
      forward: forwardMessages, selection: selection, observeChatSetup: observeChatSetup)
  }

  /// The forward picker for `messageId` of `conversationId`, for a screen outside the chat that
  /// forwards from it, as the attachment viewer does.
  @MainActor
  public func forwardSheet(
    conversationId: String, messageId: String, onDismiss: @escaping () -> Void,
    onForwarded: @escaping () -> Void
  ) -> AnyView {
    AnyView(
      ForwardPickerSheet(
        viewModel: forwardPicker, sourceConversationId: conversationId, messageIds: [messageId],
        onDismiss: onDismiss, onForwarded: { _ in onForwarded() }))
  }
}
