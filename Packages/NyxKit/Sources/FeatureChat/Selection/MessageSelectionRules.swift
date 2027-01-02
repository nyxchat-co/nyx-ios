import NyxDesignSystem
import NyxDomain
import NyxFoundation

/// What the action bar of a message selection offers, in the order it shows them.
enum MessageAction: CaseIterable {
  case copy
  case selectText
  case edit
  case forward
  case save
  case share
  case pin
  case unpin
  case remind
  case editReminder
  case removeReminder
  case delete
}

/// What a selection of messages allows: nyx-android's `MessageSelectionRules`. Pure,
/// so the bar, the delete sheet and the tests read one definition.
///
/// - **Copy** is offered only when every selected message is a text with something in it: a media
///   message, a deleted one and a view-once one have no text to put on the clipboard.
/// - **Select text** is offered under the same rule for exactly one message: its text opens in a
///   sheet where a part of it can be picked.
/// - **Edit** is offered for exactly one message that `EditRules` lets its author edit, while the
///   composer takes an edit (`ChatUiState.canReply`): not while searching, editing already, or held.
/// - **React** is the picker above the bar, offered for exactly one message that `ReactionRules`
///   takes a reaction to (`reactionTarget`); it is not an action of the bar.
/// - **Forward** is offered when `ForwardRules` takes every message and the chat they are in.
/// - **Save** and **Share** are offered for exactly one message, for the attachment `exportTarget`
///   names, each only when its export menu lists it.
/// - **Pin** is offered for exactly one message that `PinRules` lets be pinned, **Unpin** for one
///   that is pinned already.
/// - **Remind me** is offered for exactly one note of the Note to self chat that has no reminder
///   (`ReminderRules.canRemind`), **Edit reminder** and **Remove reminder** for one that has.
/// - **Delete** is always offered. Delete for everyone is offered inside it only when
///   `canDeleteForEveryone`.
enum MessageSelectionRules {
  /// Whether `row` can be selected. A scheduled message has the menu of its own: nothing of it can
  /// be copied, forwarded or deleted for others.
  static func isSelectable(_ row: ChatRow.MessageRow) -> Bool { row.scheduledAt == nil }

  /// The actions offered for `selected`, messages of `conversation`; empty for an empty selection.
  /// `isOwn` says whether a message is one we sent, which decides Edit together with `canReply`.
  static func actionsOf(
    _ selected: [Message], in conversation: Conversation?, canReply: Bool,
    isOwn: (Message) -> Bool, pinnedIds: Set<String> = [], takesActions: Bool = true,
    exports: [ExportAction] = []
  ) -> [MessageAction] {
    if selected.isEmpty { return [] }
    var actions: [MessageAction] = []
    if copyText(selected) != nil { actions.append(.copy) }
    if selected.count == 1, copyText(selected) != nil { actions.append(.selectText) }
    if editTarget(selected, in: conversation, canReply: canReply, isOwn: isOwn) != nil {
      actions.append(.edit)
    }
    if canForward(selected, from: conversation) { actions.append(.forward) }
    if selected.count == 1 {
      if exports.contains(.save) { actions.append(.save) }
      if exports.contains(.share) { actions.append(.share) }
    }
    if takesActions, selected.count == 1, let only = selected.first {
      if pinnedIds.contains(only.id) {
        if PinRules.canUnpin(in: conversation) { actions.append(.unpin) }
      } else if PinRules.canPin(only, in: conversation) {
        actions.append(.pin)
      }
    }
    if let only = selected.first, selected.count == 1,
      ReminderRules.canRemind(only, in: conversation)
    {
      actions += only.reminder == nil ? [.remind] : [.editReminder, .removeReminder]
    }
    actions.append(.delete)
    return actions
  }

  /// The attachment Save and Share act on, when one message is selected: the one pressed, or, for a
  /// press beside the tiles, the only one of the message that can be exported.
  static func exportTarget(
    _ selected: [Message], pressed: String?, canExport: Bool, isWhistle: Bool,
    isOwn: (Message) -> Bool
  ) -> AttachmentUi? {
    guard selected.count == 1, let only = selected.first, !only.isDeleted, !only.viewOnce,
      let media = mediaSummary(
        only, isOwn: isOwn(only), canExport: canExport, isWhistle: isWhistle)
    else { return nil }
    return attachmentToExport(pressed: pressed, items: media.items)
  }

  /// nyx-android's `attachmentToSave`: the pressed item if it can be exported, else, with none
  /// pressed, the only one of `items` that can.
  static func attachmentToExport(pressed: String?, items: [AttachmentUi]) -> AttachmentUi? {
    if let pressed {
      return items.first { KotlinText.equals($0.id, pressed) && $0.actions.contains(.export) }
    }
    let exportable = items.filter { $0.actions.contains(.export) }
    return exportable.count == 1 ? exportable[0] : nil
  }

  /// The message Edit acts on: the only one selected, when the composer takes an edit and
  /// `EditRules` lets its author edit it.
  static func editTarget(
    _ selected: [Message], in conversation: Conversation?, canReply: Bool,
    isOwn: (Message) -> Bool
  ) -> Message? {
    guard canReply, selected.count == 1, let only = selected.first,
      EditRules.canEdit(only, in: conversation, isOwn: isOwn(only))
    else { return nil }
    return only
  }

  /// The message the reaction picker acts on: the only one selected, when `ReactionRules` takes a
  /// reaction to it.
  static func reactionTarget(_ selected: [Message], in conversation: Conversation?) -> Message? {
    guard selected.count == 1, let only = selected.first,
      ReactionRules.canReact(only, in: conversation)
    else { return nil }
    return only
  }

  /// The text Copy puts on the clipboard: the texts of `selected` in the order they were sent, one
  /// to a line; nil when any of them is not a text, so Copy is not offered.
  static func copyText(_ selected: [Message]) -> String? {
    if selected.isEmpty || !selected.allSatisfy(isCopyable) { return nil }
    return selected.sorted { $0.timestamp < $1.timestamp }.map(\.content).joined(separator: "\n")
  }

  /// Whether every message of `selected` can be forwarded out of `conversation`, and there are no
  /// more than a forward takes.
  static func canForward(_ selected: [Message], from conversation: Conversation?) -> Bool {
    guard let conversation, !selected.isEmpty, selected.count <= ForwardRules.maxMessages,
      ForwardRules.canForwardFrom(conversation)
    else { return false }
    return selected.allSatisfy(ForwardRules.canForward)
  }

  /// Whether every message of `selected` can be deleted for everyone (`DeleteRules`).
  static func canDeleteForEveryone(
    _ selected: [Message], in conversation: Conversation?, isOwn: (Message) -> Bool
  ) -> Bool {
    DeleteRules.canDeleteForEveryone(selected, in: conversation, isOwn: isOwn)
  }

  private static func isCopyable(_ message: Message) -> Bool {
    message.type == .text && !message.isDeleted && !message.viewOnce
      && !KotlinText.isBlank(message.content)
  }
}
