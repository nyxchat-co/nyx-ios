import NyxFoundation
import Testing

@testable import NyxDomain

/// `Conversation`: the name it is shown under, its other participant, and the filters' string keys.
struct ConversationModelTests {
  private func participant(_ id: String, _ name: String, current: Bool = false) -> Participant {
    Participant(
      userId: id, displayName: name, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: current)
  }

  private func conversation(
    _ type: ConversationType, name: String? = nil, others: [Participant]
  ) -> Conversation {
    Conversation(
      id: "c-1", name: name, participants: [participant("me", "Me", current: true)] + others,
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }

  @Test(
    "should read a mute as running until its end, and as over after it, with no write",
    arguments: [
      (nil, false), (Int64(999), false), (1_000, false), (1_001, true), (.max, true),
    ] as [(Int64?, Bool)])
  func mutedAtTheBoundary(mutedUntil: Int64?, muted: Bool) {
    var chat = conversation(.direct, others: [])
    chat.mutedUntil = mutedUntil

    #expect(chat.isMuted(at: 1_000) == muted)
  }

  @Test("should show a direct chat under the other participant's name, or Unknown")
  func directName() {
    #expect(
      conversation(.direct, name: "ignored", others: [participant("a", "Alice")]).displayName
        == "Alice")
    #expect(conversation(.direct, others: []).displayName == "Unknown")
  }

  @Test("should show a group under its name, or up to three other members' names")
  func groupName() {
    let members = ["Alice", "Bob", "Carol", "Dave"].map { participant($0, $0) }

    #expect(conversation(.group, name: "Crew", others: members).displayName == "Crew")
    #expect(conversation(.group, others: members).displayName == "Alice, Bob, Carol")
    #expect(conversation(.group, others: []).displayName == "")
  }

  @Test("should show a whistle under its organisation's name, the other participant's, or Unknown")
  func whistleName() {
    #expect(
      conversation(.whistle, name: "Desk", others: [participant("o", "Org")]).displayName == "Desk")
    #expect(conversation(.whistle, others: [participant("o", "Org")]).displayName == "Org")
    #expect(conversation(.whistle, others: []).displayName == "Unknown")
  }

  @Test("should give the other participant of a direct conversation only")
  func otherParticipant() {
    let alice = participant("a", "Alice")

    #expect(conversation(.direct, others: [alice]).getOtherParticipant() == alice)
    #expect(conversation(.group, others: [alice]).getOtherParticipant() == nil)
    #expect(conversation(.whistle, others: [alice]).getOtherParticipant() == nil)
  }

  // MARK: A connection the other person has not accepted

  private static let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds

  private func scanned(
    _ type: ConversationType = .direct, status: ConversationStatus = .pending,
    createdAt: Int64 = 1_000
  ) -> Conversation {
    var chat = conversation(type, others: [participant("a", "Alice")])
    chat.status = status
    chat.createdAt = createdAt
    return chat
  }

  @Test("should wait for the accept of a pending direct conversation within the invitation's life")
  func pendingConnectionWaits() {
    #expect(scanned().pendingConnectionState(now: 1_000) == .waiting)
    #expect(scanned().pendingConnectionState(now: 1_000 + Self.ttl) == .waiting)
  }

  @Test("should call a pending direct conversation expired once the invitation's life has passed")
  func pendingConnectionExpires() {
    #expect(scanned().pendingConnectionState(now: 1_000 + Self.ttl + 1) == .expired)
  }

  @Test("should say nothing of a conversation that is not a pending direct one")
  func pendingConnectionOnlyForPendingDirect() {
    let late = 1_000 + Self.ttl + 1
    #expect(scanned(status: .active).pendingConnectionState(now: late) == nil)
    #expect(scanned(status: .closed).pendingConnectionState(now: late) == nil)
    #expect(scanned(.group).pendingConnectionState(now: late) == nil)
    // A whistle is pending too, until the organisation accepts, and is not a connection
    #expect(scanned(.whistle).pendingConnectionState(now: late) == nil)
  }

  @Test("should have unread messages while its count is above zero or it is marked unread")
  func unread() {
    var chat = conversation(.direct, others: [])
    #expect(!chat.hasUnreadMessages)
    chat.unreadCount = 1
    #expect(chat.hasUnreadMessages)
    chat.unreadCount = 0
    chat.markedUnread = true
    #expect(chat.hasUnreadMessages)
  }

  @Test("should be neither hidden nor marked unread unless said")
  func hiddenDefaults() {
    let chat = conversation(.direct, others: [])
    #expect(!chat.isHidden && !chat.markedUnread)
  }

  @Test(
    "should draw a direct chat with our picture of the contact over theirs, and no other chat",
    arguments: [
      (ConversationType.direct, Int64?.none, false, nil),
      (.direct, nil, true, "3:c-1"),
      (.direct, 8, false, "local 8:c-1"),
      (.direct, 8, true, "local 8:c-1"),
      (.group, 8, true, "3:c-1"),
      (.group, 8, false, nil),
      (.whistle, 8, true, nil),
    ] as [(ConversationType, Int64?, Bool, String?)])
  func pictureShown(type: ConversationType, localRev: Int64?, hasTheirs: Bool, shown: String?) {
    var chat = conversation(type, others: [])
    chat.localPictureRev = localRev
    chat.hasAvatar = hasTheirs
    chat.avatarRev = 3

    let ref = chat.pictureRef.map {
      ($0.part == .localAvatar ? "local " : "") + $0.attachmentId
    }
    #expect(ref == shown)
    #expect(chat.pictureRef?.avatarConversationId == shown.map { _ in "c-1" })
  }

  @Test("should label the filters with the Android string resources")
  func filterKeys() {
    #expect(
      ChatFilter.allCases.map(\.displayNameKey) == [
        "filter_all", "filter_messages", "filter_groups", "filter_unread",
      ])
    #expect(
      SearchFilter.allCases.map(\.displayNameKey) == [
        "filter_messages", "filter_groups", "filter_people",
      ])
  }

  @Test("should start the chat menu closed, with nothing selected")
  func menuDefaults() {
    let state = ChatMenuUiState()

    #expect(!state.shouldShowModal)
    #expect(state.selectedConversation == nil)
    #expect(!state.shouldShowDeleteConfirmation)
  }
}
