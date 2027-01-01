import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing

@testable import FeatureChat

/// The chat header's title and image, derived from the conversation row alone, and the composer's
/// draft rules: nyx-android's `ChatUiStateTest`, case for case.
///
/// A whistle has no "other participant" in the DIRECT sense, so its header reads the organisation
/// the row was opened with. Before this, a whistle header fell through to "Unknown User".
///
/// A whistle thread also caps each message at 16 000 characters of the body that leaves, U+0000
/// removed (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"); other chats have
/// no character cap. The byte budget every chat text is held to is checked when Send is pressed, so
/// it shows no counter and hides no Send button.
///
/// A closed whistle and a group we left take nothing more, so their composer leaves the screen;
/// every other chat, a pending whistle included, keeps one. No chat has a composer until its
/// conversation row has loaded, since only the row says whether one belongs there.
struct ChatUiStateTests {
  private static let orgId = "org_demo"
  private static let orgName = "Nyx Demo Desk"
  private static let openerDid = "did:peer:2.opener"
  private static let threadDid = "did:peer:2.thread"
  private static let logoUrl = "https://mediator.example/orgs/org_demo/logo.png"

  // MARK: The note to self

  @Test("the note to self has no header name of its own, keeps its composer and takes a message")
  func noteToSelf() {
    let state = ChatUiState(conversation: .noteToSelf(id: "note-1"))

    #expect(state.isNoteToSelf)
    #expect(state.headerTitle == nil)
    #expect(state.showsComposer && state.canSendMessage && state.canReply)
    #expect(!ChatUiState(conversation: Conversation.noteToSelf(id: "x")).isWhistle)
  }

  // MARK: A connection nobody accepted

  private static func scannedConnection(createdAt: Int64) -> ChatUiState {
    ChatUiState(
      conversation: conversation(
        type: .direct, name: nil, participants: [ownParticipant()], avatarUrl: nil,
        status: .pending, createdAt: createdAt))
  }

  @Test("a connection inside its invitation's lifetime waits: no message, a neutral banner")
  func waitingConnection() {
    let state = Self.scannedConnection(createdAt: SystemClock().currentTimeMillis)

    #expect(state.pendingConnection == .waiting)
    #expect(!state.canSendMessage)
    #expect(!state.canReply)
    #expect(ChatStatusBannerContent(state: state) == .connectionWaiting)
    #expect(ChatStatusBannerContent.connectionWaiting.messageKey == .connectionWaitingBanner)
    #expect(!ChatStatusBannerContent.connectionWaiting.isError)
  }

  @Test("a connection past its invitation's lifetime is expired: no message, a neutral banner")
  func expiredConnection() {
    let state = Self.scannedConnection(createdAt: 0)

    #expect(state.pendingConnection == .expired)
    #expect(!state.canSendMessage)
    #expect(ChatStatusBannerContent(state: state) == .connectionExpired)
    #expect(ChatStatusBannerContent.connectionExpired.messageKey == .connectionExpiredBanner)
    #expect(!ChatStatusBannerContent.connectionExpired.isError)
  }

  @Test("an accepted connection has no wait, takes a message and shows no banner")
  func acceptedConnection() {
    let state = ChatUiState(
      conversation: Self.conversation(
        type: .direct, name: nil, participants: [Self.ownParticipant()], avatarUrl: nil))

    #expect(state.pendingConnection == nil)
    #expect(state.canSendMessage)
    #expect(ChatStatusBannerContent(state: state) == nil)
  }

  // MARK: Encryption notice

  @Test(
    "the notice shows in a direct chat, a group and a whistle once the oldest message is in",
    arguments: [ConversationType.direct, .group, .whistle])
  func noticeShowsInEveryKindOfChat(type: ConversationType) {
    let state = ChatUiState(
      conversation: Self.conversation(
        type: type, name: "Chat", participants: [Self.ownParticipant()], avatarUrl: nil))

    #expect(state.showsEncryptionNotice)
  }

  @Test("the notice waits for the conversation, the messages and the oldest page")
  func noticeWaits() {
    var state = ChatUiState(conversation: Self.whistle())
    #expect(state.showsEncryptionNotice)

    // Older messages continue above the window: the notice is theirs to come
    state.hasOlderMessages = true
    #expect(!state.showsEncryptionNotice)
    state.hasOlderMessages = false

    state.isLoadingMessages = true
    #expect(!state.showsEncryptionNotice)
    state.isLoadingMessages = false

    state.conversation = nil
    #expect(!state.showsEncryptionNotice)
  }

  @Test("whistle header shows the organisation name from the row")
  func whistleHeaderName() {
    let state = ChatUiState(conversation: Self.whistle())

    #expect(state.headerTitle == Self.orgName)
  }

  @Test(
    "whistle header keeps the organisation after accept rebinds its participant to the thread DID"
  )
  func whistleHeaderAfterRebind() {
    let state = ChatUiState(
      conversation: Self.whistle(
        participants: [Self.ownParticipant(), Self.organisation(userId: Self.threadDid)]))

    #expect(state.headerTitle == Self.orgName)
  }

  @Test("whistle header falls back to the organisation participant when the row name is blank")
  func whistleHeaderBlankName() {
    let state = ChatUiState(conversation: Self.whistle(name: "  "))

    #expect(state.headerTitle == Self.orgName)
  }

  @Test("whistle header is null when nothing names the organisation")
  func whistleHeaderNil() {
    // Nil rather than the domain's untranslated "Unknown": the screen supplies its own localized
    // fallback.
    let state = ChatUiState(
      conversation: Self.whistle(name: nil, participants: [Self.ownParticipant()]))

    #expect(state.headerTitle == nil)
  }

  @Test("whistle header carries the organisation logo url")
  func whistleHeaderLogo() {
    let state = ChatUiState(conversation: Self.whistle(avatarUrl: Self.logoUrl))

    #expect(state.headerLogoUrl == Self.logoUrl)
  }

  @Test("direct header keeps the other participant and carries no logo")
  func directHeader() {
    let state = ChatUiState(
      conversation: Self.conversation(
        type: .direct,
        name: nil,
        participants: [Self.ownParticipant(), Self.person("did:peer:2.alice", "Alice Johnson")],
        // Set defensively: only a whistle's row url is an organisation logo.
        avatarUrl: Self.logoUrl))

    #expect(state.headerTitle == "Alice Johnson")
    #expect(state.headerLogoUrl == nil)
  }

  @Test("group header keeps the group name and carries no logo")
  func groupHeader() {
    let state = ChatUiState(
      conversation: Self.conversation(
        type: .group,
        name: "Release crew",
        participants: [Self.ownParticipant(), Self.person("did:peer:2.mark", "Mark Anderson")],
        avatarUrl: Self.logoUrl))

    #expect(state.headerTitle == "Release crew")
    #expect(state.headerLogoUrl == nil)
  }

  @Test("header is empty while the conversation loads")
  func headerWhileLoading() {
    let state = ChatUiState(conversation: nil)

    #expect(state.headerTitle == nil)
    #expect(state.headerLogoUrl == nil)
  }

  // MARK: Composer draft

  @Test("message limit is 16 000 for a whistle and absent elsewhere")
  func messageLimit() {
    #expect(ChatUiState(conversation: Self.whistle()).messageLimit == 16_000)
    #expect(ChatUiState(conversation: Self.direct()).messageLimit == nil)
    #expect(ChatUiState(conversation: Self.group()).messageLimit == nil)
    #expect(ChatUiState(conversation: nil).messageLimit == nil)
  }

  @Test("message character count ignores U+0000 and surrounding whitespace")
  func characterCountIgnoresNul() {
    let whistle = Self.whistle()
    #expect(
      ChatUiState(conversation: whistle, messageInput: "  \u{0000}hi\u{0000}  ")
        .messageCharacterCount == 2)
    #expect(ChatUiState(conversation: whistle, messageInput: "\u{0000}").messageCharacterCount == 0)
    #expect(
      ChatUiState(conversation: whistle, messageInput: "\u{0000} \n\u{0000}")
        .messageCharacterCount == 0)
    #expect(ChatUiState(conversation: whistle, messageInput: "").messageCharacterCount == 0)
  }

  @Test("message character count keeps the space a leading U+0000 shields from trimming")
  func characterCountLeadingNul() {
    // The row is trimmed as typed and loses its U+0000 only when packed, so " hi" leaves.
    let state = ChatUiState(conversation: Self.whistle(), messageInput: "\u{0000} hi")

    #expect(state.messageCharacterCount == 3)
  }

  @Test("a whistle draft is over the limit only past 16 000 characters")
  func whistleOverLimit() {
    let atLimit = ChatUiState(
      conversation: Self.whistle(),
      messageInput: String(repeating: "x", count: MessageText.maxWhistleTextLength))
    let overLimit = ChatUiState(
      conversation: Self.whistle(),
      messageInput: String(repeating: "x", count: MessageText.maxWhistleTextLength + 1))

    #expect(!atLimit.isMessageOverLimit)
    #expect(atLimit.canSendDraft)
    #expect(overLimit.isMessageOverLimit)
    #expect(!overLimit.canSendDraft)
  }

  @Test("a direct draft is never over a limit")
  func directNeverOverLimit() {
    let state = ChatUiState(
      conversation: Self.direct(),
      messageInput: String(repeating: "x", count: MessageText.maxWhistleTextLength + 1))

    #expect(!state.isMessageOverLimit)
    #expect(state.canSendDraft)
  }

  @Test(
    "should keep Send available and show no counter for a direct or group draft over the chat budget"
  )
  func overBudgetKeepsSend() {
    // The chat budget is told only when Send is pressed, so Send has to stay reachable
    let overBudget = String(repeating: "x", count: MessageText.maxChatTextBytes + 1)

    for conversation in [Self.direct(), Self.group()] {
      let state = ChatUiState(conversation: conversation, messageInput: overBudget)

      #expect(state.canSendDraft, "\(conversation.type)")
      #expect(!state.isMessageOverLimit, "\(conversation.type)")
      #expect(state.messageLimit == nil, "\(conversation.type)")
    }
  }

  @Test("a draft of nothing but U+0000 and whitespace cannot be sent")
  func nulDraftCannotBeSent() {
    #expect(!ChatUiState(conversation: Self.direct(), messageInput: "").canSendDraft)
    #expect(!ChatUiState(conversation: Self.direct(), messageInput: "  \n").canSendDraft)
    #expect(!ChatUiState(conversation: Self.direct(), messageInput: "\u{0000}").canSendDraft)
    #expect(
      !ChatUiState(conversation: Self.whistle(), messageInput: "\u{0000} \u{0000}").canSendDraft)
    #expect(ChatUiState(conversation: Self.direct(), messageInput: "\u{0000}a").canSendDraft)
  }

  // MARK: Composer visibility

  @Test("a closed whistle has no composer")
  func closedWhistleNoComposer() {
    // E2E finding L1: the pill and the "N / 16000" counter stayed on screen and took no input.
    let state = ChatUiState(conversation: Self.whistle(status: .closed))

    #expect(state.isWhistleClosed)
    #expect(!state.showsComposer)
  }

  @Test("an open whistle keeps its composer")
  func openWhistleComposer() {
    let state = ChatUiState(conversation: Self.whistle(status: .active))

    #expect(state.showsComposer)
    #expect(state.canSendMessage)
  }

  @Test("a pending whistle keeps its composer but it takes no input")
  func pendingWhistleComposer() {
    // Acceptance opens it, so it stays in place, disabled, under the pending banner.
    let state = ChatUiState(conversation: Self.whistle(status: .pending))

    #expect(state.showsComposer)
    #expect(!state.canSendMessage)
  }

  @Test("direct chats keep their composer in every status, groups until we leave")
  func directKeepsComposer() {
    // CLOSED means nothing for a direct chat; it stays PENDING until the other person accepts and
    // has always been writable meanwhile. A group is CLOSED once we left it.
    for status in ConversationStatus.allCases {
      #expect(ChatUiState(conversation: Self.direct(status)).showsComposer, "direct \(status)")
    }
    #expect(ChatUiState(conversation: Self.group(.active)).showsComposer)
    #expect(ChatUiState(conversation: Self.group(.pending)).showsComposer)
  }

  @Test("a group we left has no composer and takes no input")
  func leftGroupNoComposer() {
    let state = ChatUiState(conversation: Self.group(.closed))

    #expect(state.isGroupLeft)
    #expect(!state.isWhistleClosed)
    #expect(!state.showsComposer)
    #expect(!state.canSendMessage)
  }

  // MARK: Leaving a group

  @Test("leaving is offered on an active group only")
  func leavingOnActiveGroupOnly() {
    #expect(ChatUiState(conversation: Self.group(.active)).canLeaveGroup)
    #expect(!ChatUiState(conversation: Self.group(.closed)).canLeaveGroup)
    #expect(!ChatUiState(conversation: Self.group(.pending)).canLeaveGroup)
    #expect(!ChatUiState(conversation: Self.direct()).canLeaveGroup)
    #expect(!ChatUiState(conversation: Self.whistle(status: .active)).canLeaveGroup)
    #expect(!ChatUiState(conversation: nil).canLeaveGroup)
  }

  @Test("leaving is not offered again while a leave is under way")
  func noLeaveWhileLeaving() {
    #expect(!ChatUiState(conversation: Self.group(), isLeavingGroup: true).canLeaveGroup)
  }

  @Test("a chat this linked device cannot write in yet offers nothing that tells the other side")
  func notSetUpTakesNoActions() {
    for chat in [Self.direct(), Self.group()] {
      var state = ChatUiState(conversation: chat)
      state.groupAdmin = GroupAdmin(isUs: true)
      let group = chat.type == .group
      let offered = [true, group, group, group]
      func offers() -> [Bool] {
        [state.canSetTimer, state.canLeaveGroup, state.canRemoveMembers, state.canRenameGroup]
      }

      state.chatSetup = .notSetUp
      #expect(state.actingConversation == nil)
      #expect(offers() == [false, false, false, false])

      state.chatSetup = nil
      #expect(state.actingConversation == chat)
      #expect(offers() == offered)
    }
  }

  @Test("only a group we left reads as left")
  func onlyLeftGroupReadsLeft() {
    #expect(!ChatUiState(conversation: Self.group(.active)).isGroupLeft)
    #expect(!ChatUiState(conversation: Self.whistle(status: .closed)).isGroupLeft)
    #expect(!ChatUiState(conversation: Self.direct(.closed)).isGroupLeft)
  }

  @Test("there is no composer until the conversation loads")
  func noComposerUntilLoaded() {
    // The chat data observation's first value clears both loading flags before any row arrives,
    // so the flags alone cannot say whether the row is there yet.
    #expect(!ChatUiState().showsComposer)
    #expect(!ChatUiState(conversation: nil).showsComposer)
    #expect(
      !ChatUiState(conversation: nil, isLoadingMessages: true, isLoadingConversation: true)
        .showsComposer)
    #expect(
      !ChatUiState(conversation: nil, isLoadingMessages: false, isLoadingConversation: false)
        .showsComposer)
  }

  @Test("a reply cannot start while the search bar covers the composer")
  func noReplyWhileSearching() {
    let state = ChatUiState(conversation: Self.direct())
    #expect(state.canReply)

    var searching = state
    searching.isSearching = true
    #expect(!searching.canReply)
  }

  @Test("the search reads its position, its neighbours and its empty result from the match list")
  func searchPosition() {
    var state = ChatUiState(conversation: Self.direct())
    state.isSearching = true
    state.searchQuery = "x "
    state.searchedQuery = "x"
    state.searchMatchIds = ["new", "mid", "old"]

    #expect(state.currentSearchMatchId == "new")
    #expect(!state.canSearchNewer)
    #expect(state.canSearchOlder)
    #expect(!state.searchHasNoResults)

    state.searchIndex = 2
    #expect(state.currentSearchMatchId == "old")
    #expect(state.canSearchNewer)
    #expect(!state.canSearchOlder)

    // Nothing matched what was searched, and the field still holds that query
    state.searchMatchIds = []
    #expect(state.currentSearchMatchId == nil)
    #expect(state.searchHasNoResults)

    // Typing on: the new query has not been searched yet
    state.searchQuery = "xy"
    #expect(!state.searchHasNoResults)
  }

  @Test("a loaded conversation shows its composer even while its messages still load")
  func composerWhileMessagesLoad() {
    #expect(ChatUiState(conversation: Self.direct(), isLoadingMessages: true).showsComposer)
  }

  @Test(
    "received items may leave a direct or group chat, never a whistle, and nothing before the row loads"
  )
  func canExportAttachments() {
    #expect(ChatUiState(conversation: Self.direct()).canExportAttachments)
    #expect(ChatUiState(conversation: Self.group()).canExportAttachments)
    #expect(!ChatUiState(conversation: Self.whistle()).canExportAttachments)
    #expect(!ChatUiState(conversation: nil).canExportAttachments)
  }

  @Test("a member who left keeps their name on old messages but is not listed as a member")
  func leftMemberKeepsName() {
    // Given Carol left: the member table's current rows and the participants no longer name her,
    // the group's senders still do
    let state = ChatUiState(
      conversation: Self.group(),
      groupMembers: [
        GroupMember(name: "Current User", groupDid: "did:peer:2.self"),
        GroupMember(name: "Alice", groupDid: "did:peer:2.alice"),
      ],
      groupSenders: [
        GroupMember(name: "Current User", groupDid: "did:peer:2.self"),
        GroupMember(name: "Alice", groupDid: "did:peer:2.alice"),
        GroupMember(name: "Carol", groupDid: "did:peer:2.carol"),
      ])

    #expect(state.senderNameFor("did:peer:2.carol") == "Carol")
    #expect(state.members.map(\.groupDid) == ["did:peer:2.self", "did:peer:2.alice"])
  }

  @Test("a nickname names the person in a direct chat and in a group, and our row has our picture")
  func nicknames() throws {
    var direct = Self.direct()
    direct.nickname = "Mum"
    let peer = try #require(direct.getOtherParticipant()).userId
    let own = try #require(direct.participants.first { $0.isCurrentUser }).userId
    #expect(ChatUiState(conversation: direct).senderNameFor(peer) == "Mum")
    #expect(ChatUiState(conversation: direct).senderNameFor(own) != "Mum")

    var group = Self.group()
    group.memberNicknames = ["did:peer:2.alice": "Mum"]
    let picture = AttachmentImageRef.avatar(of: "chat-1", rev: 2)
    var state = ChatUiState(
      conversation: group,
      groupMembers: [
        GroupMember(name: "Current User", groupDid: "did:peer:2.self"),
        GroupMember(
          name: "Alice", groupDid: "did:peer:2.alice", picture: picture, nickname: "Mum"),
      ])
    state.ownPicture = .avatar(of: nil, rev: 7)
    #expect(state.senderNameFor("did:peer:2.alice") == "Mum")
    #expect(state.members.map(\.name) == ["Current User", "Mum"])
    #expect(state.members.map(\.picture) == [.avatar(of: nil, rev: 7), picture])
  }

  // MARK: Fixtures

  // MARK: The composer's link preview

  private static let draftPreview = LinkPreviewDraft.ready(
    url: "https://example.org/a", preview: LinkPreview(url: "https://example.org/a", title: "T"))

  @Test("the composer shows the preview of the draft, loading or ready")
  func composerShowsThePreview() {
    var state = ChatUiState(conversation: Self.direct())
    #expect(state.composerLinkPreview == nil)

    state.linkPreviewDraft = .loading(url: "https://example.org/a")
    #expect(state.composerLinkPreview == .loading(url: "https://example.org/a"))
    state.linkPreviewDraft = Self.draftPreview
    #expect(state.composerLinkPreview == Self.draftPreview)
  }

  @Test("the composer shows nothing of a preview the user closed")
  func composerHidesADismissedPreview() {
    var state = ChatUiState(conversation: Self.direct())
    state.linkPreviewDraft = .dismissed(url: "https://example.org/a")

    #expect(state.composerLinkPreview == nil)
  }

  @Test("the composer shows no preview while a voice note or an attachment is held")
  func composerHidesThePreviewUnderAnAttachment() {
    var state = ChatUiState(conversation: Self.direct())
    state.linkPreviewDraft = Self.draftPreview

    state.pendingVoiceNote = PendingVoiceNote(durationMs: 1_000)
    #expect(state.composerLinkPreview == nil)

    state.pendingVoiceNote = nil
    state.pendingAttachments = [
      PendingAttachment(sourceUri: "file:///a.jpg", kind: .image, origin: .photoPicker)
    ]
    #expect(state.composerLinkPreview == nil)
  }

  private static func direct(_ status: ConversationStatus = .active) -> Conversation {
    conversation(
      type: .direct, name: nil,
      participants: [ownParticipant(), person("did:peer:2.alice", "Alice Johnson")],
      avatarUrl: nil, status: status)
  }

  private static func group(_ status: ConversationStatus = .active) -> Conversation {
    conversation(
      type: .group, name: "Release crew",
      participants: [ownParticipant(), person("did:peer:2.mark", "Mark Anderson")],
      avatarUrl: nil, status: status)
  }

  private static func whistle(
    name: String? = orgName,
    participants: [Participant]? = nil,
    avatarUrl: String? = nil,
    status: ConversationStatus = .active
  ) -> Conversation {
    conversation(
      type: .whistle, name: name,
      participants: participants ?? [ownParticipant(), organisation()],
      avatarUrl: avatarUrl, status: status)
  }

  private static func conversation(
    type: ConversationType,
    name: String?,
    participants: [Participant],
    avatarUrl: String?,
    status: ConversationStatus = .active,
    createdAt: Int64 = 0
  ) -> Conversation {
    Conversation(
      id: "conversation_1",
      name: name,
      participants: participants,
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: createdAt,
      updatedAt: 0,
      type: type,
      status: status,
      avatarUrl: avatarUrl,
      orgId: type == .whistle ? orgId : nil)
  }

  private static func ownParticipant() -> Participant {
    Participant(
      userId: "did:peer:2.self", displayName: "Current User", avatarUrl: nil, role: .owner,
      joinedAt: 0, isCurrentUser: true)
  }

  private static func organisation(userId: String = openerDid) -> Participant {
    person(userId, orgName)
  }

  private static func person(_ userId: String, _ displayName: String) -> Participant {
    Participant(
      userId: userId, displayName: displayName, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: false)
  }
}
