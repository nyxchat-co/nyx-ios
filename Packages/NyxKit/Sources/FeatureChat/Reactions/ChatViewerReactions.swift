import NyxDesignSystem
import SwiftUI

/// The chat's quick reactions and full emoji picker for a screen outside the chat that reacts to
/// its messages, as the attachment viewer does: the same bar, the same most-used emoji, the same
/// toggle through `MessageReactionsViewModel.react`.
public final class ChatViewerReactions {
  let reactions: MessageReactionsViewModel

  public init(reactions: MessageReactionsViewModel) {
    self.reactions = reactions
  }

  @MainActor
  public func bar(messageId: String, ownDid: String?, onMore: @escaping () -> Void) -> AnyView {
    AnyView(
      ViewerReactionBar(
        reactions: reactions, messageId: messageId, ownDid: ownDid, onMore: onMore))
  }

  @MainActor
  public func picker(messageId: String, ownDid: String?, onDismiss: @escaping () -> Void)
    -> AnyView
  {
    AnyView(
      EmojiPickerSheet(
        recent: reactions.recentEmoji,
        held: reactions.strips(ownDid: ownDid)[messageId]?.ownEmoji,
        onPick: { [reactions] emoji in
          reactions.react(messageId, emoji)
          onDismiss()
        },
        onDismiss: onDismiss))
  }
}

/// The bar, with the refusals of the reactions the way the chat shows them and the pick's haptic.
private struct ViewerReactionBar: View {
  let reactions: MessageReactionsViewModel
  let messageId: String
  let ownDid: String?
  let onMore: () -> Void

  @Environment(\.inAppNotifier) private var notifier
  @State private var picks = 0

  var body: some View {
    ReactionPicker(
      bar: reactions.quickBar,
      held: reactions.strips(ownDid: ownDid)[messageId]?.ownEmoji,
      onPick: {
        picks += 1
        reactions.react(messageId, $0)
      },
      onMore: onMore
    )
    .sensoryFeedback(.impact, trigger: picks)
    .onAppear { reactions.onAppear() }
    .task { await showNotices(of: reactions, in: notifier) }
  }
}

/// Shows each refusal the reactions tell, until the task is cancelled.
@MainActor
func showNotices(of reactions: MessageReactionsViewModel, in notifier: InAppNotifier?) async {
  for await notice in reactions.notices { notifier?.show(notice) }
}
