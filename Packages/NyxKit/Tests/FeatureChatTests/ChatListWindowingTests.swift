import NyxDomain
import Testing

@testable import FeatureChat

/// The rules of a list that holds the newest messages only (`ChatListWindowing`, `ArrivalTally`):
/// when it asks for older ones, when it is away from the newest, which row it holds still while
/// older ones are added, and the count on the jump-to-latest button.
///
/// Android keeps these in `ChatScreen`'s effects, which its UI tests do not reach; the screen
/// draws from these rules, so they are pinned here.
struct ChatListWindowingTests {
  private static let ownDid = "did:peer:2.Ez6LSpSelf"
  private static let aliceDid = "did:peer:2.Ez6LSpAlice"

  private static func range(_ first: Int, _ last: Int) -> ChatListWindowing.VisibleRange {
    ChatListWindowing.VisibleRange(first: first, last: last)
  }

  // MARK: Which rows are on screen

  @Test("the range of the rows on screen runs from the newest to the oldest of them")
  func visibleRange() {
    let keys = (0..<10).map { "k\($0)" }

    let range = ChatListWindowing.visibleRange(of: ["k3", "k4", "k6"], in: keys)

    #expect(range == Self.range(3, 6))
  }

  @Test("no row of the list on screen is no range")
  func noVisibleRange() {
    #expect(ChatListWindowing.visibleRange(of: [], in: ["a", "b"]) == nil)
    #expect(ChatListWindowing.visibleRange(of: ["gone"], in: ["a", "b"]) == nil)
  }

  // MARK: Away from the newest message

  @Test("the list is away from the newest message past the rows that still follow it")
  func awayFromLatest() {
    let follow = ChatListScrolling.followLatestAnchorIndex

    #expect(!ChatListWindowing.isAwayFromLatest(Self.range(0, 9)))
    #expect(!ChatListWindowing.isAwayFromLatest(Self.range(follow, 9)))
    #expect(ChatListWindowing.isAwayFromLatest(Self.range(follow + 1, 9)))
    #expect(!ChatListWindowing.isAwayFromLatest(nil))
  }

  // MARK: Near the oldest message

  @Test("the page of older messages is asked for 30 rows from the oldest one held")
  func asksForOlderNearTheOldest() {
    // 200 rows held, indexes 0 to 199
    #expect(!ChatListWindowing.shouldLoadOlder(Self.range(100, 169), rowCount: 200))
    #expect(ChatListWindowing.shouldLoadOlder(Self.range(100, 170), rowCount: 200))
    #expect(ChatListWindowing.shouldLoadOlder(Self.range(180, 199), rowCount: 200))
  }

  @Test("a list shorter than the distance is near its oldest row from the start")
  func shortListIsNearItsOldest() {
    #expect(ChatListWindowing.shouldLoadOlder(Self.range(0, 5), rowCount: 20))
  }

  @Test("nothing on screen, or no rows, asks for nothing")
  func nothingToAskFor() {
    #expect(!ChatListWindowing.shouldLoadOlder(nil, rowCount: 200))
    #expect(!ChatListWindowing.shouldLoadOlder(Self.range(0, 0), rowCount: 0))
  }

  // MARK: The row held still while the oldest row held changes

  @Test("older rows added hold the oldest row on screen still")
  func anchorAfterPrepend() {
    let old = ["n", "m", "l", "k", "j"]
    let new = old + ["i", "h", "g"]

    let anchor = ChatListWindowing.anchorAfterWindowChange(
      old: old, new: new, visible: ["m", "l", "k"])

    #expect(anchor == "k")
  }

  @Test("the oldest rows dropped hold the oldest row on screen that is left still")
  func anchorAfterDrop() {
    let old = ["n", "m", "l", "k", "j"]
    // A message at the newest end, and the oldest two gone
    let new = ["o", "n", "m", "l"]

    #expect(
      ChatListWindowing.anchorAfterWindowChange(old: old, new: new, visible: ["m", "l", "k"])
        == "l")
    #expect(
      ChatListWindowing.anchorAfterWindowChange(old: old, new: new, visible: ["k", "j"]) == nil)
  }

  @Test("a message at the newest end, or a change inside the list, holds nothing still")
  func noAnchorWithoutOldestChange() {
    let old = ["n", "m", "l", "k"]

    #expect(
      ChatListWindowing.anchorAfterWindowChange(
        old: old, new: ["o"] + old, visible: ["m", "l"]) == nil)
    #expect(
      ChatListWindowing.anchorAfterWindowChange(old: old, new: old, visible: ["m", "l"]) == nil)
  }

  @Test("with none of the old rows on screen nothing is held still, and a first list holds none")
  func noAnchorWithoutVisibleRows() {
    let old = ["n", "m"]

    #expect(
      ChatListWindowing.anchorAfterWindowChange(old: old, new: old + ["l"], visible: []) == nil)
    #expect(
      ChatListWindowing.anchorAfterWindowChange(old: [], new: ["a", "b"], visible: ["a"]) == nil)
  }

  @Test("the anchor puts the top of a row where asked, from the fractions of row and viewport")
  func anchorPointPlacesTheTop() {
    // A row of 100 in a viewport of 700, its top at 150: the point at y of the row sits at y of the
    // viewport, so top + y * 100 = y * 700
    let point = ChatListWindowing.anchorPoint(
      placingTopAt: 150, rowHeight: 100, viewportHeight: 700)

    #expect(point.x == 0.5)
    #expect(abs(150 + point.y * 100 - point.y * 700) < 0.001)
    // Partly above the viewport, and a row as tall as the viewport
    #expect(
      ChatListWindowing.anchorPoint(placingTopAt: -40, rowHeight: 100, viewportHeight: 700).y < 0)
    #expect(
      ChatListWindowing.anchorPoint(placingTopAt: 0, rowHeight: 700, viewportHeight: 700) == .top)
  }

  // MARK: The count on the jump-to-latest button

  @Test("messages arriving while away are counted, and the first look counts nothing")
  func arrivalsCountWhileAway() {
    var tally = ArrivalTally()
    tally.rowsChanged(Self.rows("a", "b"), firstVisibleIndex: 0, isAway: false)
    #expect(tally.unseenCount == 0)

    // Away from the newest message, with the first visible row below the arrivals
    tally.rowsChanged(Self.rows("a", "b", "c"), firstVisibleIndex: 5, isAway: true)
    tally.rowsChanged(Self.rows("a", "b", "c", "d"), firstVisibleIndex: 5, isAway: true)

    #expect(tally.unseenCount == 2)
  }

  @Test("messages arriving at the bottom of the screen are not counted")
  func arrivalsAtTheBottomAreNotCounted() {
    var tally = ArrivalTally()
    tally.rowsChanged(Self.rows("a"), firstVisibleIndex: 0, isAway: false)

    tally.rowsChanged(Self.rows("a", "b"), firstVisibleIndex: 0, isAway: false)

    #expect(tally.unseenCount == 0)
  }

  @Test("our own message is not an arrival")
  func ownMessageIsNotAnArrival() {
    var tally = ArrivalTally()
    tally.rowsChanged(Self.rows("a"), firstVisibleIndex: 0, isAway: false)

    tally.rowsChanged(Self.rows("a", "mine", own: ["mine"]), firstVisibleIndex: 5, isAway: true)

    #expect(tally.unseenCount == 0)
  }

  @Test("a message that was seen and comes again is counted once")
  func seenMessageIsNotCountedAgain() {
    var tally = ArrivalTally()
    tally.rowsChanged(Self.rows("a"), firstVisibleIndex: 0, isAway: false)
    tally.rowsChanged(Self.rows("a", "b"), firstVisibleIndex: 5, isAway: true)

    // A status change redraws the same rows
    tally.rowsChanged(Self.rows("a", "b"), firstVisibleIndex: 5, isAway: true)

    #expect(tally.unseenCount == 1)
  }

  @Test("back at the newest message, or on a jump there, the count starts again")
  func countResetsAtLatest() {
    var tally = ArrivalTally()
    tally.rowsChanged(Self.rows("a"), firstVisibleIndex: 0, isAway: false)
    tally.rowsChanged(Self.rows("a", "b", "c"), firstVisibleIndex: 5, isAway: true)
    #expect(tally.unseenCount == 2)

    tally.backAtLatest()

    #expect(tally.unseenCount == 0)
    // The messages counted before are known now: the next arrival is the only one
    tally.rowsChanged(Self.rows("a", "b", "c", "d"), firstVisibleIndex: 5, isAway: true)
    #expect(tally.unseenCount == 1)
  }

  @Test("older rows landing in the window are not arrivals, as they are above the first visible")
  func olderRowsAreNotArrivals() {
    var tally = ArrivalTally()
    // Rows are newest first: "c" is index 0
    tally.rowsChanged(Self.rows("b", "c"), firstVisibleIndex: 0, isAway: false)

    // A page of older messages: "a" is the oldest, at the end of the rows
    tally.rowsChanged(Self.rows("a", "b", "c"), firstVisibleIndex: 0, isAway: true)

    #expect(tally.unseenCount == 0)
  }

  /// The rows of messages with these ids, oldest first as given, from Alice unless the id is in
  /// `own`.
  private static func rows(_ ids: String..., own: Set<String> = []) -> [ChatRow] {
    buildChatRows(
      messages: ids.enumerated().map { index, id in
        Message(
          id: id, conversationId: "conversation_1", senderId: own.contains(id) ? ownDid : aliceDid,
          content: "Message body", timestamp: Int64(index + 1) * 1_000, status: .sent, type: .text)
      }, currentUserDid: ownDid)
  }
}
