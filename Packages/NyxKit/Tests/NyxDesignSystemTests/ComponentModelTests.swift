import Accessibility
import Foundation
import NyxL10n
import Testing

@testable import NyxDesignSystem

/// The values the components pick from their inputs: messages, labels, colours and the chat
/// row's text.
struct ComponentModelTests {
  @Test("each delete confirmation type has its own message, the Android one")
  func deleteMessages() {
    #expect(DeleteConfirmationType.chat.messageKey.rawValue == "delete_confirmation_chat")
    #expect(DeleteConfirmationType.group.messageKey.rawValue == "delete_confirmation_group")
    #expect(
      DeleteConfirmationType.activeGroup.messageKey.rawValue == "delete_confirmation_active_group"
    )
    #expect(DeleteConfirmationType.contact.messageKey.rawValue == "delete_confirmation_contact")
    #expect(
      DeleteConfirmationType.selection.messageKey.rawValue == "delete_confirmation_selection")
  }

  @Test("the selection's confirmation says how many conversations it deletes")
  func selectionDeleteMessage() {
    let modal = DeleteConfirmationModal(
      isVisible: true, itemType: .selection, count: 3, onDeleteConfirmed: { _ in }, onDismiss: {})

    #expect(modal.message == L10n.string(.deleteConfirmationSelection, 3))
    #expect(modal.message.contains("3"))
  }

  @Test("the other confirmations ignore the count")
  func singleDeleteMessage() {
    let modal = DeleteConfirmationModal(
      isVisible: true, itemType: .chat, count: 3, onDeleteConfirmed: { _ in }, onDismiss: {})

    #expect(modal.message == L10n.string(.deleteConfirmationChat))
  }

  @Test("with a group we administer among them, the dialog says who takes it over")
  func deletePassesAdminOn() {
    let modal = DeleteConfirmationModal(
      isVisible: true, itemType: .selection, count: 3, passesAdminOn: true,
      onDeleteConfirmed: { _ in }, onDismiss: {})

    #expect(modal.message.hasPrefix(L10n.string(.deleteConfirmationSelection, 3)))
    #expect(modal.message.hasSuffix(L10n.string(.groupAdminAutomatic)))
  }

  @Test("the also-delete choice is worded per type, and a note to self has none")
  func alsoDeleteChoicePerType() {
    #expect(
      AlsoDeleteChoice.of(count: 1, type: .direct, name: "Ana")?.label.contains("Ana") == true)
    #expect(AlsoDeleteChoice.of(count: 1, type: .group, name: "Crew") != nil)
    #expect(
      AlsoDeleteChoice.of(count: 1, type: .whistle, name: "Org")?.label.contains("Org") == true)
    #expect(
      AlsoDeleteChoice.of(count: 3, type: nil, name: nil)?.label == L10n.string(.deleteAlsoMany))
    #expect(AlsoDeleteChoice.of(count: 1, type: .noteToSelf, name: nil) == nil)
  }

  @Test("the also-delete box is unticked at the second opening, and counts only when offered")
  func alsoDeleteBoxStartsUnticked() {
    var tick = AlsoDeleteTick()
    #expect(!tick.checked)

    tick.checked = true
    #expect(tick.confirmed(offered: true))
    #expect(!tick.confirmed(offered: false))

    tick.reopen()
    #expect(!tick.checked)
    #expect(!tick.confirmed(offered: true))
  }

  @Test("the chat menu's actions take Android's labels and glyphs")
  func menuActions() {
    #expect(
      ChatMenuModalAction.allCases.map(\.labelKey.rawValue) == [
        "chat_menu_action_chat", "chat_menu_action_mute", "chat_menu_action_unmute",
        "chat_menu_action_delete",
      ]
    )
    #expect(
      ChatMenuModalAction.allCases.map(\.icon) == [.messageCircle, .volumeOff, .volume2, .trash])
  }

  // nyx-android's `LeaveGroupUiTest`, the menu's two cases: `MenuItemsList` with and without
  // `onLeaveGroupClick`, read through the entries the menu draws and the tap it carries out.

  @Test("should offer Leave group when the screen gives it, above Delete, and call it")
  @MainActor
  func offersLeaveGroup() {
    var leaves = 0
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { actions.append($0) },
      onLeaveGroup: { leaves += 1 })

    #expect(menu.entries == [.mute, .leaveGroup, .delete])
    menu.select(.leaveGroup)

    #expect(leaves == 1)
    #expect(actions.isEmpty)
  }

  @Test("should offer Use on this device first when the screen gives it, and call it")
  @MainActor
  func offersUseHere() {
    var asks = 0
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in }, onUseHere: { asks += 1 })

    #expect(menu.entries == [.useHere, .mute, .delete])
    #expect(menu.entries.first?.labelKey == .linkedChatUseHere)
    menu.select(.useHere)

    #expect(asks == 1)
  }

  @Test("should leave Leave group out when the screen does not give it")
  @MainActor
  func leavesLeaveGroupOut() {
    let menu = ChatMenuModal(chat: Self.menuChat, onDismiss: {}, onAction: { _ in })

    #expect(!menu.entries.contains(.leaveGroup))
    #expect(menu.entries == [.mute, .delete])
  }

  @Test("the chat menu's entries take Android's labels and glyphs, Mute first and Delete last")
  @MainActor
  func menuEntries() {
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { actions.append($0) }, onCloseWhistle: {},
      onLeaveGroup: {})

    #expect(menu.entries == [.mute, .closeWhistle, .leaveGroup, .delete])
    #expect(
      menu.entries.map(\.labelKey.rawValue) == [
        "chat_menu_action_mute", "whistles_close_action", "group_leave_action",
        "chat_menu_action_delete",
      ]
    )
    #expect(menu.entries.map(\.icon) == [.volumeOff, .circleMinus, .logout, .trash])
    menu.select(.delete)
    #expect(actions == [.delete])
  }

  @Test("the disappearing-messages entry follows Search and Media and leads Mute, when given")
  @MainActor
  func menuTimerEntry() {
    var tapped = 0
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in }, onSearch: {}, onMedia: {},
      onTimer: { tapped += 1 })

    #expect(menu.entries == [.search, .media, .timer, .mute, .delete])
    #expect(ChatMenuModal.Entry.timer.labelKey.rawValue == "chat_menu_action_disappearing")
    #expect(ChatMenuModal.Entry.timer.icon == .clock)
    menu.select(.timer)
    #expect(tapped == 1)

    let without = ChatMenuModal(chat: Self.menuChat, onDismiss: {}, onAction: { _ in })
    #expect(!without.entries.contains(.timer))
  }

  @Test("the contact info entry follows the timer and leads Mute, when given")
  @MainActor
  func menuContactInfoEntry() {
    var tapped = 0
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in }, onTimer: {},
      onContactInfo: { tapped += 1 })

    #expect(menu.entries == [.timer, .contactInfo, .mute, .delete])
    #expect(ChatMenuModal.Entry.contactInfo.labelKey.rawValue == "chat_menu_action_contact_info")
    menu.select(.contactInfo)
    #expect(tapped == 1)

    let without = ChatMenuModal(chat: Self.menuChat, onDismiss: {}, onAction: { _ in })
    #expect(!without.entries.contains(.contactInfo))
  }

  @Test("the call entries head the menu, when given")
  @MainActor
  func menuCallEntries() {
    var calls: [String] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in },
      onVoiceCall: { calls.append("voice") }, onVideoCall: { calls.append("video") },
      onSearch: {})

    #expect(menu.entries == [.voiceCall, .videoCall, .search, .mute, .delete])
    #expect(ChatMenuModal.Entry.voiceCall.icon == .phone)
    #expect(ChatMenuModal.Entry.videoCall.icon == .video)
    menu.select(.voiceCall)
    menu.select(.videoCall)
    #expect(calls == ["voice", "video"])
  }

  @Test("a status chip says where the conversation stands, in Android's words")
  func chipLabels() {
    #expect(
      StatusChipKind.allCases.map(\.labelKey.rawValue) == [
        "whistles_status_pending", "whistles_status_closed", "group_status_left",
        "group_status_removed", "connection_status_waiting", "connection_status_expired",
      ]
    )
  }

  @Test("a banner announces its icon's label, then its message")
  func bannerAnnouncement() {
    #expect(
      StatusBanner.announcement(iconLabel: "Warning", message: "Offline") == "Warning, Offline")
  }

  @Test("a polite announcement speaks the text as it is, at low priority")
  func politeAnnouncement() {
    let announcement = PoliteAnnouncement.announcement("Warning, Offline")
    #expect(String(announcement.characters) == "Warning, Offline")
    #expect(announcement.runs.count == 1)
    #expect(
      announcement.runs.allSatisfy { $0.accessibilitySpeechAnnouncementPriority == .low })
  }

  @Test("a row is unread while it has an unread message")
  func unread() {
    let row = ChatItemModel(id: "1", title: "Ana", avatar: .unknownPerson)
    #expect(!row.isUnread)
    var unread = row
    unread.unreadCount = 1
    #expect(unread.isUnread)
  }

  @Test("a direct chat's preview is the message; a group's credits its sender first")
  func previewText() {
    let date = Date(timeIntervalSince1970: 0)
    #expect(ChatItemModel.LastMessage(preview: "Hi", timestamp: date).text == "Hi")
    let named = ChatItemModel.LastMessage(
      preview: "Hi", groupSender: .named("Ana"), timestamp: date)
    #expect(named.text == L10n.string(.chatItemGroupPreview, "Ana", "Hi"))
    #expect(named.text.hasPrefix("Ana"))
    #expect(named.text.hasSuffix("Hi"))
    let you = ChatItemModel.LastMessage(preview: "Hi", groupSender: .you, timestamp: date)
    #expect(
      you.text == L10n.string(.chatItemGroupPreview, L10n.string(.chatMessageSenderYou), "Hi"))
    let unknown = ChatItemModel.LastMessage(preview: "Hi", groupSender: .unknown, timestamp: date)
    #expect(unknown.text == L10n.string(.chatItemGroupPreview, L10n.string(.chatUnknownUser), "Hi"))
  }

  @Test("the time is hours and minutes on a 24 hour clock, whatever the locale prefers")
  func timeText() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    // 2023-11-14 22:13:20 UTC.
    let evening = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(
      ChatItemModel.timeText(evening, locale: Locale(identifier: "en_US"), timeZone: utc) == "22:13"
    )
    #expect(
      ChatItemModel.timeText(evening, locale: Locale(identifier: "de"), timeZone: utc) == "22:13")
    #expect(
      ChatItemModel.timeText(
        Date(timeIntervalSince1970: 0),
        locale: Locale(identifier: "en_US"),
        timeZone: utc
      ) == "00:00"
    )
    let belgrade = try #require(TimeZone(identifier: "Europe/Belgrade"))
    #expect(
      ChatItemModel.timeText(evening, locale: Locale(identifier: "sr-Latn"), timeZone: belgrade)
        == "23:13"
    )
  }

  /// The group a menu is opened on.
  private static let menuChat = ChatItemModel(
    id: "group_1", title: "Release crew", avatar: .group(imageURL: nil))
}

/// The port of nyx-android's `ChatMenuMuteUiTest`: the conversation menu's Mute entry is a row like
/// Delete, named for what a tap does, and the menu has no Chat entry. Read through the entries the
/// menu draws and the tap it carries out, as `LeaveGroupUiTest`'s cases are.
struct ChatMenuMuteUiTests {
  @Test("should offer Mute first for a conversation that is not muted, and send MUTE")
  @MainActor
  func offersMuteFirst() {
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { actions.append($0) })

    #expect(menu.entries == [.mute, .delete])
    #expect(!menu.entries.contains(.unmute))
    menu.select(.mute)

    #expect(actions == [.mute])
  }

  @Test("should offer Unmute for a muted conversation, and send UNMUTE")
  @MainActor
  func offersUnmute() {
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.mutedMenuChat, onDismiss: {}, onAction: { actions.append($0) })

    #expect(menu.entries == [.unmute, .delete])
    #expect(!menu.entries.contains(.mute))
    menu.select(.unmute)

    #expect(actions == [.unmute])
  }

  @Test("the menu offers no entry that opens the conversation")
  @MainActor
  func offersNoChatEntry() {
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in }, onCloseWhistle: {},
      onLeaveGroup: {})

    #expect(menu.entries.allSatisfy { $0.labelKey != ChatMenuModalAction.chat.labelKey })
  }

  private static let menuChat = ChatItemModel(
    id: "group_1", title: "Release crew", avatar: .group(imageURL: nil))
  private static let mutedMenuChat = ChatItemModel(
    id: "group_1", title: "Release crew", avatar: .group(imageURL: nil), isMuted: true)
}

/// The port of nyx-android's `ChatMenuSearchUiTest`: the Search entry is the first row, and only for
/// a caller that can search. Read through the entries the menu draws and the tap it carries out, as
/// `LeaveGroupUiTest`'s cases are.
struct ChatMenuSearchUiTests {
  @Test("should not offer Search without a search callback")
  @MainActor
  func offersNoSearchWithoutACallback() {
    let menu = ChatMenuModal(chat: Self.menuChat, onDismiss: {}, onAction: { _ in })

    #expect(!menu.entries.contains(.search))
    #expect(menu.entries.contains(.mute))
  }

  @Test("should offer Search above Mute when a search callback is given, and call it")
  @MainActor
  func offersSearchAboveMute() throws {
    var searched = 0
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { actions.append($0) },
      onSearch: { searched += 1 })

    #expect(menu.entries == [.search, .mute, .delete])
    #expect(menu.entries.map(\.labelKey.rawValue).first == "chat_menu_action_search")
    #expect(menu.entries.map(\.icon).first == .search)
    menu.select(.search)

    #expect(searched == 1)
    // Search is not routed through the action callback
    #expect(actions.isEmpty)
  }

  @Test("should offer Media after Search and above Mute, and call its own callback")
  @MainActor
  func offersMediaAfterSearch() {
    var opened = 0
    var actions: [ChatMenuModalAction] = []
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { actions.append($0) },
      onSearch: {}, onMedia: { opened += 1 })

    #expect(menu.entries == [.search, .media, .mute, .delete])
    #expect(menu.entries[1].labelKey.rawValue == "chat_menu_action_media")
    #expect(menu.entries[1].icon == .photo)
    menu.select(.media)

    #expect(opened == 1)
    #expect(actions.isEmpty)
  }

  @Test("should not offer Media without a callback, as the list screens' long press has none")
  @MainActor
  func offersNoMediaWithoutACallback() {
    let menu = ChatMenuModal(
      chat: Self.menuChat, onDismiss: {}, onAction: { _ in }, onSearch: {})

    #expect(!menu.entries.contains(.media))
  }

  private static let menuChat = ChatItemModel(
    id: "chat_1", title: "Alice", avatar: .group(imageURL: nil))
}
