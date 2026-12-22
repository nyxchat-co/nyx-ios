import NyxDomain
import NyxL10n
import Testing

@testable import NyxDesignSystem

/// The label and glyph of each action of a selection, nyx-android's `ConversationAction.label()`
/// and `.icon()`: the same wording in every locale, and a glyph of its own for each.
struct ConversationActionUiTests {
  private static let all: [ConversationAction] = [
    .pin, .unpin, .mute, .unmute, .markRead, .markUnread, .hide, .unhide, .closeWhistle, .delete,
  ]

  @Test("each action takes Android's string")
  func labels() {
    #expect(
      Self.all.map(\.labelKey.rawValue) == [
        "conversation_action_pin", "conversation_action_unpin", "chat_menu_action_mute",
        "chat_menu_action_unmute", "conversation_action_mark_read",
        "conversation_action_mark_unread", "chat_menu_action_hide",
        "conversation_action_unhide", "whistles_close_action", "chat_menu_action_delete",
      ])
  }

  @Test("each label has text")
  func labelsHaveText() {
    for action in Self.all {
      #expect(!L10n.string(action.labelKey).isEmpty)
      #expect(L10n.string(action.labelKey) != action.labelKey.rawValue)
    }
  }

  @Test("each action has a glyph of its own, and so do the two sides of a toggle")
  func icons() {
    #expect(Set(Self.all.map(\.icon)).count == Self.all.count)
  }

  @Test("the destructive actions are the ones that ask a confirmation")
  func destructive() {
    #expect(Self.all.filter(\.isDestructive) == [.closeWhistle, .delete])
  }
}
