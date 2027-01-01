import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// The fixtures of the Chats tab's components.
enum ChatsComponentFixture {
  static func participant(_ userId: String, _ name: String, isCurrentUser: Bool = false)
    -> Participant
  {
    Participant(
      userId: userId, displayName: name, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: isCurrentUser)
  }

  static func message(
    senderId: String = "did:key:zBob", content: String = "Hello", type: MessageType = .text,
    timestamp: Int64 = 1_700_000_000_000
  ) -> Message {
    Message(
      id: "message-1", conversationId: "conversation-1", senderId: senderId, content: content,
      timestamp: timestamp, status: .delivered, type: type)
  }

  static func conversation(
    type: ConversationType,
    status: ConversationStatus = .active,
    name: String? = "Projekat",
    participants: [Participant] = [],
    lastMessage: Message? = nil,
    avatarUrl: String? = nil,
    unreadCount: Int = 0,
    isMuted: Bool = false
  ) -> Conversation {
    Conversation(
      id: "conversation-1", name: name, participants: participants, lastMessage: lastMessage,
      unreadCount: unreadCount, isPinned: false, mutedUntil: isMuted ? .max : nil, createdAt: 0,
      updatedAt: 0,
      type: type, status: status, avatarUrl: avatarUrl)
  }

  static func searchResult(
    type: ConversationType = .direct, senderName: String = "Ana",
    content: String = "See you at the station", isFromCurrentUser: Bool = false
  ) -> MessageSearchResult {
    MessageSearchResult(
      messageId: "m-1", conversationId: "c-1", conversationName: "Ana", conversationAvatarUrl: nil,
      conversationType: type, senderName: senderName, senderId: "s-1", messageContent: content,
      timestamp: 0, isFromCurrentUser: isFromCurrentUser)
  }
}

/// `ChatItemModel(conversation:)`: the row `ChatItem.kt` draws for a conversation, and the note
/// to self's (`ChatItemNoteToSelfTest`).
struct ChatItemModelConversationTests {
  typealias Fixture = ChatsComponentFixture

  @Test("should show the localised name for the note and answer a tap with its id")
  func noteToSelfRow() {
    let note = ChatItemModel(conversation: .noteToSelf(id: "note-1"))

    #expect(note.title == L10n.string(.noteToSelfTitle))
    #expect(note.id == "note-1")
    // The note is always first, so its pin says nothing
    #expect(!note.isPinned)
  }

  @Test("a direct chat shows the other person's avatar, and the unknown person with no one")
  func directAvatar() {
    let chat = Fixture.conversation(
      type: .direct, name: nil,
      participants: [
        Fixture.participant("me", "Me", isCurrentUser: true),
        Participant(
          userId: "ana", displayName: "Ana", avatarUrl: "https://example.org/ana.png",
          role: .member, joinedAt: 0, isCurrentUser: false),
      ])
    #expect(
      ChatItemModel(conversation: chat).avatar
        == .person(name: "Ana", imageURL: URL(string: "https://example.org/ana.png")))
    #expect(ChatItemModel(conversation: chat).title == "Ana")

    let empty = Fixture.conversation(type: .direct, name: nil)
    #expect(ChatItemModel(conversation: empty).avatar == .unknownPerson)
  }

  @Test(
    "a chat with a timer carries its lifetime and says it in short, and one without says nothing")
  func disappearingTimer() {
    var chat = Fixture.conversation(type: .direct)
    #expect(ChatItemModel(conversation: chat).disappearSecs == 0)
    #expect(ChatItemModel.timerText(0) == nil)

    chat.disappearSecs = 604_800
    #expect(ChatItemModel(conversation: chat).disappearSecs == 604_800)
    #expect(ChatItemModel.timerText(604_800, locale: Locale(identifier: "en")) == "1 wk")
  }

  @Test("a group shows its picture and a whistle its organisation's logo")
  func groupAndWhistleAvatars() {
    let url = "https://example.org/picture.png"
    #expect(
      ChatItemModel(conversation: Fixture.conversation(type: .group, avatarUrl: url)).avatar
        == .group(imageURL: URL(string: url)))
    #expect(
      ChatItemModel(conversation: Fixture.conversation(type: .whistle, avatarUrl: url)).avatar
        == .organization(logoURL: URL(string: url)))
  }

  @Test("a row marked unread by hand reads as unread with no count, and a count alone does too")
  func unreadMark() {
    let plain = ChatItemModel(conversation: Fixture.conversation(type: .direct))
    #expect(!plain.isUnread)
    #expect(!plain.markedUnread)

    let counted = ChatItemModel(conversation: Fixture.conversation(type: .direct, unreadCount: 2))
    #expect(counted.isUnread)

    var marked = plain
    marked.markedUnread = true
    #expect(marked.isUnread)
    #expect(marked.unreadCount == 0)
  }

  @Test("the row carries the conversation's pin and unread mark")
  func pinAndMarkFromConversation() {
    var conversation = Fixture.conversation(type: .direct)
    conversation.isPinned = true
    conversation.markedUnread = true

    let row = ChatItemModel(conversation: conversation)

    #expect(row.isPinned)
    #expect(row.markedUnread)
  }

  @Test("a draft is the row's preview, a blank one is none")
  func draftPreview() {
    var conversation = Fixture.conversation(type: .direct)

    for (stored, shown) in [("see you", "see you"), ("  \n", nil), (nil, nil)]
      as [(String?, String?)]
    {
      conversation.draftText = stored
      #expect(ChatItemModel(conversation: conversation).draft == shown)
    }
  }

  @Test("the row keeps the conversation's id, unread count and mute")
  func countsAndMute() {
    let row = ChatItemModel(
      conversation: Fixture.conversation(type: .direct, unreadCount: 3, isMuted: true))
    #expect(row.id == "conversation-1")
    #expect(row.unreadCount == 3)
    #expect(row.isMuted)
  }

  @Test("an attachment with no caption previews as its kind, and a caption as itself")
  func attachmentPreview() {
    let photo = Fixture.conversation(
      type: .direct, lastMessage: Fixture.message(content: "", type: .image))
    #expect(
      ChatItemModel(conversation: photo).lastMessage?.preview
        == L10n.string(.attachmentPreviewPhoto))

    let caption = Fixture.conversation(
      type: .direct, lastMessage: Fixture.message(content: "The second page", type: .image))
    #expect(ChatItemModel(conversation: caption).lastMessage?.preview == "The second page")
  }

  @Test("a direct chat's preview names no sender; a group's credits its sender")
  func groupSender() {
    let direct = Fixture.conversation(type: .direct, lastMessage: Fixture.message())
    #expect(ChatItemModel(conversation: direct).lastMessage?.groupSender == nil)

    let group = Fixture.conversation(
      type: .group, participants: [Fixture.participant("did:key:zBob", "Bob")],
      lastMessage: Fixture.message())
    #expect(ChatItemModel(conversation: group).lastMessage?.groupSender == .named("Bob"))

    let left = Fixture.conversation(type: .group, lastMessage: Fixture.message())
    #expect(
      ChatItemModel(conversation: left, leftMemberNames: ["did:key:zBob": "Old Bob"])
        .lastMessage?.groupSender == .named("Old Bob"))
  }

  @Test("the time is the message's, from its milliseconds")
  func timestamp() {
    let chat = Fixture.conversation(
      type: .direct, lastMessage: Fixture.message(timestamp: 1_700_000_000_500))
    #expect(
      ChatItemModel(conversation: chat).lastMessage?.timestamp
        == Date(timeIntervalSince1970: 1_700_000_000.5))
  }

  @Test(
    "only a whistle that is not active and a closed group show a status chip",
    arguments: [
      (ConversationType.whistle, ConversationStatus.pending, false, StatusChipKind.whistlePending),
      (.whistle, .closed, false, .whistleClosed),
      (.whistle, .active, false, nil),
      (.group, .closed, false, .groupLeft),
      (.group, .closed, true, .groupRemoved),
      (.group, .active, true, nil),
      (.direct, .active, false, nil),
      (.direct, .closed, false, nil),
    ] as [(ConversationType, ConversationStatus, Bool, StatusChipKind?)])
  func statusChip(
    type: ConversationType, status: ConversationStatus, wasRemoved: Bool,
    expected: StatusChipKind?
  ) {
    let row = ChatItemModel(
      conversation: Fixture.conversation(type: type, status: status),
      wasRemovedFromGroup: wasRemoved)
    #expect(row.status == expected)
  }

  @Test("a connection nobody accepted says Waiting inside its lifetime and Expired after it")
  func pendingConnectionChip() {
    let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
    let pending = Fixture.conversation(type: .direct, status: .pending)

    #expect(ChatItemModel(conversation: pending, now: ttl).status == .connectionWaiting)
    #expect(ChatItemModel(conversation: pending, now: ttl + 1).status == .connectionExpired)
  }

  @Test("only a direct conversation can be a connection that waits")
  func onlyDirectConnectionsWait() {
    for type in [ConversationType.group] {
      let pending = Fixture.conversation(type: type, status: .pending)
      #expect(ChatItemModel(conversation: pending, now: 0).status == nil)
    }
    let closed = Fixture.conversation(type: .direct, status: .closed)
    #expect(ChatItemModel(conversation: closed, now: 0).status == nil)
  }
}

/// What the Chats tab's components hand back and how they label themselves.
@MainActor
struct ChatsComponentModelTests {
  typealias Fixture = ChatsComponentFixture

  @Test(
    "deleting a conversation asks about what it deletes: getDeleteConfirmationType",
    arguments: [
      (
        ConversationType?.some(.group), ConversationStatus?.some(.active),
        DeleteConfirmationType
          .activeGroup
      ),
      (.group, .closed, .group),
      (.group, nil, .group),
      (.direct, .active, .chat),
      (.whistle, .active, .chat),
      (nil, nil, .contact),
    ] as [(ConversationType?, ConversationStatus?, DeleteConfirmationType)])
  func deleteConfirmationType(
    type: ConversationType?, status: ConversationStatus?, expected: DeleteConfirmationType
  ) {
    #expect(DeleteConfirmationType(conversationType: type, status: status) == expected)
  }

  @Test("each of the chat menu's actions is the domain's action of the same name")
  func chatMenuAction() {
    #expect(ChatMenuModalAction.chat.chatMenuAction == .chat)
    #expect(ChatMenuModalAction.mute.chatMenuAction == .mute)
    #expect(ChatMenuModalAction.unmute.chatMenuAction == .unmute)
    #expect(ChatMenuModalAction.delete.chatMenuAction == .delete)
  }

  @Test("a chat filter is labelled with its name: getFilterDisplayNameRes")
  func chatFilterLabels() {
    #expect(FilterButton.labelKey(.all) == .filterAll)
    #expect(FilterButton.labelKey(.messages) == .filterMessages)
    #expect(FilterButton.labelKey(.groups) == .filterGroups)
    for filter in ChatFilter.allCases {
      #expect(FilterButton.labelKey(filter).rawValue == filter.displayNameKey)
    }
  }

  @Test("a search filter is labelled by its key, and an unknown key reads Messages")
  func searchFilterLabels() {
    for filter in SearchFilter.allCases {
      #expect(
        SearchFilterButton.labelKey(forDisplayNameKey: filter.displayNameKey).rawValue
          == filter.displayNameKey)
    }
    #expect(SearchFilterButton.labelKey(forDisplayNameKey: "filter_all") == .filterMessages)
    #expect(SearchFilterButton.labelKey(forDisplayNameKey: "") == .filterMessages)
  }
}

/// `PeopleSearchResult`'s name: each match of the query marked.
@MainActor
struct PeopleSearchResultTests {
  private func marked(_ name: String, _ query: String) -> [(String, Bool)] {
    let text = PeopleSearchResult.highlightedName(
      name, searchQuery: query, in: .dark, markFont: .body)
    return text.runs.map { (String(text[$0.range].characters), $0.backgroundColor != nil) }
  }

  @Test("every match is marked, whatever its case, with the text around it left alone")
  func matches() {
    let runs = marked("Ana Ana", "ana")
    #expect(runs.map(\.0) == ["Ana", " ", "Ana"])
    #expect(runs.map(\.1) == [true, false, true])
  }

  @Test("a blank query, or one the name does not hold, marks nothing")
  func noMatch() {
    #expect(marked("Ana", "").map(\.1) == [false])
    #expect(marked("Ana", "  ").map(\.1) == [false])
    #expect(marked("Ana", "Marko").map(\.1) == [false])
  }

  @Test("accents and padding do not hide a match, and a mark sits on the letters as written")
  func accentsAndPadding() {
    let runs = marked("\u{1F600} Saša", " SASA ")
    #expect(runs.map(\.0) == ["\u{1F600} ", "Saša"])
    #expect(runs.map(\.1) == [false, true])
  }

  @Test("the mark is the content colour, never the accent")
  func colours() {
    let text = PeopleSearchResult.highlightedName(
      "Ana Marić", searchQuery: "mar", in: .dark, markFont: .body)
    let marked = text.runs.filter { $0.backgroundColor != nil }
    #expect(marked.map { $0.foregroundColor } == [NyxPalette.dark.content.color])
  }
}

/// `MessageSearchResultItem`: its snippet line and its time.
@MainActor
struct MessageSearchResultItemTests {
  typealias Fixture = ChatsComponentFixture
  typealias Run = MessageSearchResultItem.SnippetRun

  @Test("a group message from someone else starts with the sender's name")
  func groupSender() {
    let result = Fixture.searchResult(type: .group, senderName: "Marko", content: "At the station")
    #expect(
      MessageSearchResultItem.snippetRuns(result, searchQuery: "station", youPrefix: "You: ") == [
        Run(text: "Marko: ", kind: .sender), Run(text: "At the ", kind: .context),
        Run(text: "station", kind: .match), Run(text: "", kind: .context),
      ])
  }

  @Test("a message of ours starts with the You prefix, in a group or not")
  func ownMessage() {
    for type in [ConversationType.direct, .group] {
      let result = Fixture.searchResult(type: type, content: "Station", isFromCurrentUser: true)
      #expect(
        MessageSearchResultItem.snippetRuns(result, searchQuery: "station", youPrefix: "You: ")
          == [
            Run(text: "You: ", kind: .sender), Run(text: "", kind: .context),
            Run(text: "Station", kind: .match), Run(text: "", kind: .context),
          ])
    }
  }

  @Test("a direct message from someone else, or an empty You prefix, names no sender")
  func noSender() {
    let direct = Fixture.searchResult(content: "Hi there")
    #expect(
      MessageSearchResultItem.snippetRuns(direct, searchQuery: "there", youPrefix: "You: ") == [
        Run(text: "Hi ", kind: .context), Run(text: "there", kind: .match),
        Run(text: "", kind: .context),
      ])
    let own = Fixture.searchResult(content: "Hi there", isFromCurrentUser: true)
    #expect(
      MessageSearchResultItem.snippetRuns(own, searchQuery: "there", youPrefix: "").first
        == Run(text: "Hi ", kind: .context))
  }

  @Test("with no match the snippet has no match run")
  func noMatch() {
    let result = Fixture.searchResult(content: "Hello")
    let runs = MessageSearchResultItem.snippetRuns(result, searchQuery: "xyz", youPrefix: "You: ")
    #expect(!runs.contains { $0.kind == .match })
    #expect(runs.map(\.text).joined() == "Hello")
  }

  static let now = Date(timeIntervalSince1970: 1_710_331_200)  // Wed 2024-03-13 12:00 UTC.

  @Test(
    "today is hours and minutes, this week the weekday, this year the day, and before the year",
    arguments: [
      (Int64(1_710_317_100_000), "08:05"),  // Wed 2024-03-13 08:05
      (1_710_147_600_000, "Mon"),  // Mon 2024-03-11
      (1_710_061_200_000, "Sun"),  // Sun 2024-03-10, the first day of an American week
      (1_704_186_000_000, "Jan 2"),  // Tue 2024-01-02
      (1_703_926_800_000, "Dec 30, 2023"),  // Sat 2023-12-30
    ])
  func timestamps(timestamp: Int64, expected: String) throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    #expect(
      MessageSearchResultItem.timestampText(
        timestamp, now: Self.now, locale: Locale(identifier: "en_US"), timeZone: utc) == expected)
  }

  @Test("the week starts on the locale's first day, as java.util.Calendar's does")
  func firstWeekday() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    // Sun 2024-03-10 ends a British week, the one before Wednesday's.
    #expect(
      MessageSearchResultItem.timestampText(
        1_710_061_200_000, now: Self.now, locale: Locale(identifier: "en_GB"), timeZone: utc)
        == "10 Mar")
  }

  @Test(
    "a date takes the order and punctuation of the language",
    arguments: [
      ("de", Int64(1_704_186_000_000), "2. Jan."),
      ("ja", 1_704_186_000_000, "1月2日"),
      ("de", 1_703_926_800_000, "30. Dez. 2023"),
      ("ja", 1_703_926_800_000, "2023年12月30日"),
    ])
  func dateOrder(language: String, timestamp: Int64, expected: String) throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    #expect(
      MessageSearchResultItem.timestampText(
        timestamp, now: Self.now, locale: Locale(identifier: language), timeZone: utc) == expected)
  }

  @Test("a day of this week in another year is not this week, as Android compares the year too")
  func weekAcrossYears() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    // Wed 2025-01-01, and Mon 2024-12-30 of the same American week.
    #expect(
      MessageSearchResultItem.timestampText(
        1_735_549_200_000, now: Date(timeIntervalSince1970: 1_735_732_800),
        locale: Locale(identifier: "en_US"), timeZone: utc) == "Dec 30, 2024")
  }

  @Test("the day is the time zone's")
  func timeZone() throws {
    let belgrade = try #require(TimeZone(identifier: "Europe/Belgrade"))
    // 2024-03-12 23:30 UTC is half past midnight on Wednesday in Belgrade.
    #expect(
      MessageSearchResultItem.timestampText(
        1_710_286_200_000, now: Self.now, locale: Locale(identifier: "en_US"), timeZone: belgrade)
        == "00:30")
  }
}

/// `ComposeLineBox`: the leading Compose puts around a line.
@MainActor
struct ComposeLineBoxTests {
  @Test("half the extra height goes above the line, and none for a line tighter than the font")
  func halfLeading() {
    #expect(abs(ComposeLineBox.halfLeading(lineHeight: 24, fontLineHeight: 19.4) - 2.3) < 0.0001)
    #expect(ComposeLineBox.halfLeading(lineHeight: 16, fontLineHeight: 16.9) == 0)
    #expect(ComposeLineBox.halfLeading(lineHeight: 20, fontLineHeight: 20) == 0)
  }
}

/// `CreateGroupModal`: what the sheet draws and when it creates the group.
@MainActor
struct CreateGroupModalTests {
  @Test("Create takes a tap only with a name that is not blank, and not while creating")
  func canCreate() {
    #expect(CreateGroupModal.canCreate(groupName: "Book club", isLoading: false))
    #expect(!CreateGroupModal.canCreate(groupName: "Book club", isLoading: true))
    #expect(!CreateGroupModal.canCreate(groupName: "", isLoading: false))
    #expect(!CreateGroupModal.canCreate(groupName: " \t", isLoading: false))
  }

  @Test("the keyboard's Done creates a group with a name that is not blank, and not while creating")
  func submitCreates() {
    #expect(CreateGroupModal.submitCreates(groupName: "Book club", isLoading: false))
    #expect(!CreateGroupModal.submitCreates(groupName: "  ", isLoading: false))
    #expect(!CreateGroupModal.submitCreates(groupName: "", isLoading: false))
  }

  @Test("the keyboard's Done, still up after a tap on Create, does not create the group again")
  func submitWhileCreating() {
    #expect(!CreateGroupModal.submitCreates(groupName: "Book club", isLoading: true))
    #expect(!CreateGroupModal.submitCreates(groupName: "", isLoading: true))
  }

  @Test("Cancel and Create split the row, 12 points apart, and the labels shrink to 14 sp")
  func buttonWidths() {
    // A row 272 points wide.
    let spacing = NyxDimensions.buttonGap
    #expect(
      EqualWidthRow.childWidth(totalWidth: 272, count: 2, spacing: spacing) == (272 - spacing) / 2)
    #expect(ButtonSize.medium.fitAutoSize.minFontSize == .ui(14))
    #expect(ButtonSize.medium.fitAutoSize.maxFontSize == .ui(20))
    #expect(ButtonSize.medium.fitAutoSize.stepSize == 0.5)
    #expect(ButtonSize.medium.fitAutoSize.minimumScaleFactor == 0.7)
  }

  @Test("the texts take Android's fonts: Bricolage for the initials, field, title and buttons")
  func textStyles() {
    #expect(ComponentTextStyles.createGroupInitials.fontSize == .ui(30))
    #expect(ComponentTextStyles.createGroupInitials.letterSpacing == .ui(-1.5))
    #expect(ComponentTextStyles.createGroupInitials.lineHeight == .ui(24))
    #expect(ComponentTextStyles.createGroupField.fontFamily == .bricolageGrotesque)
    #expect(ComponentTextStyles.createGroupField.lineHeight == 0)
    #expect(ComponentTextStyles.createGroupTitle.fontSize == .ui(24))
    #expect(ComponentTextStyles.createGroupTitle.letterSpacing == .ui(-1.2))
    #expect(ComponentTextStyles.createGroupSubtitle.fontFamily == .inter)
    #expect(ComponentTextStyles.createGroupError.fontSize == .ui(14))
  }
}
