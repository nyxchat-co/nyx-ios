import NyxDomain
import Testing

@testable import FeatureChat

/// The scroll rules of the message list (`ChatListScrolling`): the search result it is sent to, and
/// whether it follows a new message.
///
/// Android keeps these in `MessagesContent`'s effects, which its UI tests do not reach; the list
/// draws from these rules, so they are pinned here.
struct ChatListScrollingTests {
  private static let ownDid = "did:peer:2.Ez6LSpSelf"
  private static let aliceDid = "did:peer:2.Ez6LSpAlice"

  // MARK: The search result

  private static func handled(_ id: String, ticket: Int = 0) -> ChatListScrolling.HandledTarget {
    ChatListScrolling.HandledTarget(id: id, ticket: ticket)
  }

  @Test("a search result whose row is on the list is scrolled to")
  func scrollsToFoundTarget() {
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 0, handled: nil, isFound: true, isReady: true)
        == .scroll)
  }

  @Test("an already handled target is dropped rather than kept")
  func dropsHandledTarget() {
    // The screen hands the target back as it re-appears from under a pushed screen, and a push
    // can cut the highlight short. Kept, the target would stop the list following new messages.
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 0, handled: Self.handled("m1"), isFound: true, isReady: true)
        == .drop)
    // The marked message deleted while it is marked
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 0, handled: Self.handled("m1"), isFound: false, isReady: true)
        == .drop)
  }

  @Test("a new jump to the message already scrolled to is scrolled to again")
  func scrollsToTheSameTargetOnANewJump() {
    // A second tap on a quote of the same original: the target is the same, the jump is not
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 2, handled: Self.handled("m1", ticket: 1), isFound: true,
        isReady: true) == .scroll)
    // The screen handing the same jump over again is still dropped
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 2, handled: Self.handled("m1", ticket: 2), isFound: true,
        isReady: true) == .drop)
  }

  @Test("a new search result after a handled one is scrolled to")
  func scrollsToNewTarget() {
    #expect(
      ChatListScrolling.targetAction(
        target: "m2", ticket: 0, handled: Self.handled("m1"), isFound: true, isReady: true)
        == .scroll)
  }

  @Test("a search result the conversation does not hold is dropped once loading settles")
  func dropsMissingTargetOnceReady() {
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 0, handled: nil, isFound: false, isReady: true)
        == .drop)
    #expect(
      ChatListScrolling.targetAction(
        target: "m1", ticket: 0, handled: nil, isFound: false, isReady: false)
        == .wait, "its row may still load")
  }

  @Test("without a search result the list is left alone")
  func waitsWithoutTarget() {
    #expect(
      ChatListScrolling.targetAction(
        target: nil, ticket: 0, handled: Self.handled("m1"), isFound: false, isReady: true)
        == .wait)
  }

  @Test("the target's row is found by its message id, newest first, and nothing else matches")
  func targetIndex() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "m1", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "m2", senderId: Self.ownDid, timestamp: 2_000),
      ],
      currentUserDid: Self.ownDid)

    let index = try #require(ChatListScrolling.targetIndex(rows, messageId: "m1"))
    #expect(rows[index].key == "msg_m1")
    #expect(ChatListScrolling.targetIndex(rows, messageId: "m2") == 0)
    #expect(ChatListScrolling.targetIndex(rows, messageId: "gone") == nil)
    #expect(ChatListScrolling.targetIndex(rows, messageId: nil) == nil)
  }

  @Test("the newest message row is the first message of the newest-first rows")
  func newestMessageRow() {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "m1", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "m2", senderId: Self.ownDid, timestamp: 2_000),
      ],
      currentUserDid: Self.ownDid)

    let newest = ChatListScrolling.newestMessageRow(rows)
    #expect(newest?.id == "m2")
    #expect(newest?.isOwn == true)
    #expect(ChatListScrolling.newestMessageRow([]) == nil)
  }

  // MARK: Following the newest message

  @Test("our own new message is always followed, wherever the list stands")
  func followsOwnMessage() {
    #expect(ChatListScrolling.followsLatest(newestIsOwn: true, nearestVisibleIndex: nil))
    #expect(ChatListScrolling.followsLatest(newestIsOwn: true, nearestVisibleIndex: 40))
  }

  @Test("someone else's new message is followed only while the user stands at the bottom")
  func followsOtherMessageAtBottom() {
    for index in 0...ChatListScrolling.followLatestAnchorIndex {
      #expect(ChatListScrolling.followsLatest(newestIsOwn: false, nearestVisibleIndex: index))
    }
    #expect(
      !ChatListScrolling.followsLatest(
        newestIsOwn: false, nearestVisibleIndex: ChatListScrolling.followLatestAnchorIndex + 1))
    #expect(!ChatListScrolling.followsLatest(newestIsOwn: false, nearestVisibleIndex: nil))
  }

  private static func message(id: String, senderId: String, timestamp: Int64) -> Message {
    Message(
      id: id, conversationId: "conversation_1", senderId: senderId, content: "Message body",
      timestamp: timestamp, status: .sent, type: .text, attachments: [])
  }
}
