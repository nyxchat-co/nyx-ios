import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureChat

/// The flattening and grouping behind the chat list: nyx-android's `ChatRowsTest`, case for case.
///
/// Worth its own tests because the ordering is doubly inverted (the list is built newest first and
/// then drawn bottom up), which makes "the row above this one" the next element, not the previous
/// one. Getting that backwards puts the avatar on the last message of a run instead of the first,
/// and nothing else in the app would notice.
///
/// The media cases check the tiles a bubble draws (`MediaSummary.items`): what each tile offers
/// (`actions`) and whether the message can still be cancelled (`canCancel`).
struct ChatRowsTests {
  static let ownDid = "did:peer:2.Ez6LSpSelf"
  static let aliceDid = "did:peer:2.Ez6LSpAlice"
  static let bobDid = "did:peer:2.Ez6LSpBob"

  /// Old enough that its date separator can never collide with today's or yesterday's.
  static let daysAgo3 =
    Int64(Date().timeIntervalSince1970 * 1_000) - 3 * 24 * 60 * 60 * 1_000

  // MARK: isOwnMessage

  @Test("a message sent under our own DID is ours")
  func ownDidIsOurs() {
    #expect(isOwnMessage(senderId: Self.ownDid, currentUserDid: Self.ownDid))
  }

  @Test("a message from another DID is not ours")
  func otherDidIsNotOurs() {
    #expect(!isOwnMessage(senderId: Self.aliceDid, currentUserDid: Self.ownDid))
  }

  @Test("nothing is ours while our own DID is unknown")
  func nothingOursWithoutDid() {
    // Better to attribute nothing than to claim every message, which is what comparing a DID
    // against the local `user_<timestamp>` id would do.
    #expect(!isOwnMessage(senderId: Self.ownDid, currentUserDid: nil))
  }

  // MARK: Date separators

  @Test("the same date a year apart is two groups, each separator stamped within its own day")
  func sameDateTwoYears() throws {
    // Given one message on 18 November of this year and one a year earlier
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    func at(_ year: Int) throws -> Int64 {
      let parts = DateComponents(year: year, month: 11, day: 18, hour: 12)
      let date = try #require(calendar.date(from: parts))
      return Int64(date.timeIntervalSince1970 * 1_000)
    }
    let older = try at(2025)
    let newer = try at(2026)
    let rows = buildChatRows(
      messages: [
        Self.message(id: "last-year", senderId: Self.aliceDid, timestamp: older),
        Self.message(id: "this-year", senderId: Self.aliceDid, timestamp: newer),
      ],
      currentUserDid: Self.ownDid,
      now: try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20))))

    // Then there are two separators with their own keys, each stamped in its own day
    let dates = rows.compactMap { row -> ChatRow.DateRow? in
      if case .date(let date) = row { date } else { nil }
    }
    #expect(dates.count == 2)
    #expect(Set(dates.map(\.key)).count == 2)
    #expect(Set(dates.map(\.timestamp)) == [older, newer])
    // The older year says its year
    #expect(dates.contains { $0.date.contains("2025") })
  }

  @Test("a message waiting for its time carries it, and a sent one does not")
  func scheduledRowCarriesItsTime() {
    var waiting = Self.message(id: "later", senderId: Self.ownDid, timestamp: Self.daysAgo3)
    waiting.status = .scheduled
    waiting.scheduledAt = Self.daysAgo3
    var sent = waiting
    sent.id = "now"
    sent.status = .sent

    let rows = buildChatRows(messages: [waiting, sent], currentUserDid: Self.ownDid)
    let scheduled = rows.compactMap { row -> (String, Int64?)? in
      if case .message(let message) = row { (message.id, message.scheduledAt) } else { nil }
    }

    #expect(Dictionary(uniqueKeysWithValues: scheduled) == ["later": Self.daysAgo3, "now": nil])
  }

  @Test("a message whose text was edited says so on its row")
  func editedRowSaysSo() throws {
    var edited = Self.message(id: "e", senderId: Self.ownDid, timestamp: Self.daysAgo3)
    edited.editedAt = Self.daysAgo3 + 1
    let plain = Self.message(id: "p", senderId: Self.ownDid, timestamp: Self.daysAgo3 + 2)

    let rows = buildChatRows(messages: [edited, plain], currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "e").edited)
    #expect(try !Self.row(rows, "p").edited)
  }

  // MARK: runPositions

  private static let minute: Int64 = 60_000

  fileprivate struct RunCase: CustomTestStringConvertible {
    let name: String
    let entries: [RunEntry]
    let expected: [RunPosition]
    var testDescription: String { name }
  }

  private static let single = RunPosition(startsRun: true, endsRun: true)
  private static let first = RunPosition(startsRun: true, endsRun: false)
  private static let middle = RunPosition(startsRun: false, endsRun: false)
  private static let last = RunPosition(startsRun: false, endsRun: true)

  fileprivate static let runCases: [RunCase] = [
    RunCase(
      name: "one message", entries: [.message(senderId: "a", timestamp: 0)], expected: [single]),
    RunCase(
      name: "same sender within the gap",
      entries: [
        .message(senderId: "a", timestamp: 0), .message(senderId: "a", timestamp: minute),
        .message(senderId: "a", timestamp: 2 * minute),
      ],
      expected: [first, middle, last]),
    RunCase(
      name: "sender change",
      entries: [.message(senderId: "a", timestamp: 0), .message(senderId: "b", timestamp: 1_000)],
      expected: [single, single]),
    RunCase(
      name: "exactly 3 minutes still joins",
      entries: [
        .message(senderId: "a", timestamp: 0), .message(senderId: "a", timestamp: 3 * minute),
      ],
      expected: [first, last]),
    RunCase(
      name: "more than 3 minutes splits",
      entries: [
        .message(senderId: "a", timestamp: 0),
        .message(senderId: "a", timestamp: 3 * minute + 1),
      ],
      expected: [single, single]),
    RunCase(
      name: "date separator or system message between",
      entries: [
        .message(senderId: "a", timestamp: 0), .divider, .message(senderId: "a", timestamp: 1_000),
      ],
      expected: [single, single, single]),
  ]

  @Test("runs are cut by sender, gap and dividers", arguments: runCases)
  fileprivate func runPositionsCut(_ run: RunCase) {
    #expect(runPositions(run.entries) == run.expected)
  }

  @Test("a message after a 3 minute gap opens a second run in the built rows")
  func gapOpensRunInRows() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "a1", senderId: Self.aliceDid, timestamp: Self.daysAgo3),
        Self.message(id: "a2", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 4 * Self.minute),
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "a1").startsRun && Self.row(rows, "a1").endsRun)
    #expect(try Self.row(rows, "a2").startsRun)
  }

  // MARK: buildChatRows

  @Test("rows run newest first so index zero is the bottom of a reversed list")
  func newestFirst() {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "oldest", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "newest", senderId: Self.aliceDid, timestamp: 2_000),
      ],
      currentUserDid: Self.ownDid)

    #expect(Self.messageIds(rows) == ["newest", "oldest"])
  }

  @Test(
    "only the first bubble of a group run draws its sender's name",
    arguments: [
      (true, true, true), (true, false, false), (false, true, false), (false, false, false),
    ]
  )
  func senderNameShown(isGroup: Bool, startsRun: Bool, expected: Bool) {
    #expect(showsSenderName(isGroup: isGroup, startsRun: startsRun) == expected)
  }

  @Test("only the first message of a run opens it")
  func firstOfRunOpensIt() throws {
    // Displayed top to bottom: alice, alice, us. Alice's burst is one turn.
    let rows = buildChatRows(
      messages: [
        Self.message(id: "a1", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "a2", senderId: Self.aliceDid, timestamp: 2_000),
        Self.message(id: "mine", senderId: Self.ownDid, timestamp: 3_000),
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "a1").startsRun, "a1 gets the wide gap above it")
    #expect(try !Self.row(rows, "a2").startsRun, "a2 stays tight under a1")
  }

  @Test("a sender who speaks again after an interruption opens a second run")
  func secondRunAfterInterruption() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "a1", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "mine", senderId: Self.ownDid, timestamp: 2_000),
        Self.message(id: "a2", senderId: Self.aliceDid, timestamp: 3_000),
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "a1").startsRun)
    #expect(try Self.row(rows, "a2").startsRun, "Alice opens a new run after we cut in")
  }

  @Test("nothing is attributed to us while our own DID is unknown")
  func nothingAttributedWithoutDid() throws {
    let rows = buildChatRows(
      messages: [Self.message(id: "mine", senderId: Self.ownDid, timestamp: 1_000)],
      currentUserDid: nil)

    #expect(try !Self.row(rows, "mine").isOwn)
  }

  @Test("each date group is closed by its own separator")
  func separatorClosesGroup() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "old", senderId: Self.aliceDid, timestamp: Self.daysAgo3),
        Self.message(
          id: "recent", senderId: Self.aliceDid,
          timestamp: Int64(Date().timeIntervalSince1970 * 1_000)),
      ],
      currentUserDid: Self.ownDid)

    let dateIndices = rows.indices.filter { if case .date = rows[$0] { true } else { false } }
    #expect(dateIndices.count == 2)
    // A separator follows its group in build order, which puts it above the group on screen.
    let recent = try #require(rows.firstIndex { $0.key == "msg_recent" })
    #expect(dateIndices[0] > recent)
  }

  @Test("a system line sits among the messages in time order and is never a bubble")
  func systemLineInTimeOrder() {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "first", senderId: Self.aliceDid, timestamp: Self.daysAgo3),
        Self.message(
          id: "line", senderId: "", timestamp: Self.daysAgo3 + 1, type: .system,
          content: SystemLineCodec.timerContent(secs: 3_600, byDid: Self.aliceDid)),
        Self.message(id: "second", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 2),
      ],
      currentUserDid: Self.ownDid)

    // Newest first in build order, so the line is between the two messages once drawn
    let keys = rows.map(\.key)
    #expect(keys.firstIndex(of: "msg_second")! < keys.firstIndex(of: "system_line")!)
    #expect(keys.firstIndex(of: "system_line")! < keys.firstIndex(of: "msg_first")!)
    #expect(Self.messageIds(rows) == ["second", "first"])
  }

  @Test("a timer line reads as a code and knows whether the change was ours")
  func timerLineDecoded() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "mine", senderId: "", timestamp: Self.daysAgo3, type: .system,
          content: SystemLineCodec.timerContent(secs: 60, byDid: Self.ownDid)),
        Self.message(
          id: "theirs", senderId: "", timestamp: Self.daysAgo3 + 1, type: .system,
          content: SystemLineCodec.timerContent(secs: 0, byDid: Self.aliceDid)),
        Self.message(
          id: "learned", senderId: "", timestamp: Self.daysAgo3 + 2, type: .system,
          content: SystemLineCodec.timerContent(secs: 3_600, byDid: nil)),
      ],
      currentUserDid: Self.ownDid)

    func system(_ id: String) throws -> ChatRow.SystemRow {
      let row = rows.lazy.compactMap { row -> ChatRow.SystemRow? in
        if case .system(let system) = row, system.id == id { system } else { nil }
      }.first
      return try #require(row)
    }
    #expect(try system("mine").line == .timerChanged(secs: 60, byDid: Self.ownDid))
    #expect(try system("mine").byOwn)
    #expect(try system("theirs").line == .timerChanged(secs: 0, byDid: Self.aliceDid))
    #expect(try !system("theirs").byOwn)
    #expect(try !system("learned").byOwn)
  }

  @Test(
    "a member line is a system row, ours when we removed the member or are the new admin, and a code we do not know is not drawn"
  )
  func memberLineDecoded() {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "joined", senderId: "", timestamp: Self.daysAgo3, type: .system,
          content: SystemLineCodec.memberContent(
            event: .joined, memberDid: Self.aliceDid, byDid: nil)),
        Self.message(
          id: "byMe", senderId: "", timestamp: Self.daysAgo3 + 1, type: .system,
          content: SystemLineCodec.memberContent(
            event: .removed, memberDid: Self.aliceDid, byDid: Self.ownDid)),
        Self.message(
          id: "byThem", senderId: "", timestamp: Self.daysAgo3 + 2, type: .system,
          content: SystemLineCodec.memberContent(
            event: .removed, memberDid: Self.ownDid, byDid: Self.aliceDid)),
        Self.message(
          id: "unknown", senderId: "", timestamp: Self.daysAgo3 + 3, type: .system,
          content: #"{"k":"member","ev":"promoted","did":"did:key:zAlice"}"#),
        Self.message(
          id: "weAreAdmin", senderId: "", timestamp: Self.daysAgo3 + 4, type: .system,
          content: SystemLineCodec.memberContent(
            event: .admin, memberDid: Self.ownDid, byDid: nil)),
        Self.message(
          id: "theyAreAdmin", senderId: "", timestamp: Self.daysAgo3 + 5, type: .system,
          content: SystemLineCodec.memberContent(
            event: .admin, memberDid: Self.aliceDid, byDid: nil)),
      ],
      currentUserDid: Self.ownDid)

    let systems = rows.compactMap { row -> ChatRow.SystemRow? in
      if case .system(let system) = row { system } else { nil }
    }
    #expect(Set(systems.map(\.id)) == ["joined", "byMe", "byThem", "weAreAdmin", "theyAreAdmin"])
    func byOwn(_ id: String) -> Bool? { systems.first { $0.id == id }?.byOwn }
    #expect(byOwn("joined") == false)
    #expect(byOwn("byMe") == true)
    #expect(byOwn("byThem") == false)
    #expect(byOwn("weAreAdmin") == true)
    #expect(byOwn("theyAreAdmin") == false)
  }

  @Test("a system message holding a code this build does not know is left out")
  func unknownSystemCodeLeftOut() {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "alien", senderId: "", timestamp: Self.daysAgo3, type: .system,
          content: #"{"k":"other"}"#),
        Self.message(
          id: "plain", senderId: "", timestamp: Self.daysAgo3 + 1, type: .system,
          content: "Some words"),
      ],
      currentUserDid: Self.ownDid)

    let keys = rows.map(\.key)
    #expect(!keys.contains("system_alien"))
    #expect(keys.contains("system_plain"))
  }

  @Test("a system line above a message ends the run: the message opens one")
  func systemLineEndsRun() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: Self.daysAgo3),
        Self.message(
          id: "line", senderId: "", timestamp: Self.daysAgo3 + 1, type: .system,
          content: SystemLineCodec.timerContent(secs: 60, byDid: nil)),
        Self.message(id: "b", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 2),
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "b").startsRun)
  }

  @Test("the encryption notice is the top of the list, above the system messages")
  func encryptionNoticeIsFirstItem() {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "system", senderId: "", timestamp: 1, type: .system),
        Self.message(id: "chat", senderId: Self.aliceDid, timestamp: 2_000),
      ],
      currentUserDid: Self.ownDid, showsEncryptionNotice: true)

    // Last in build order is topmost once the layout flips
    #expect(rows.last == .encryptionNotice)
    #expect(rows.filter { $0 == .encryptionNotice }.count == 1)
    // It is a row of its own, never a message: the messages are what they were
    #expect(Self.messageIds(rows) == ["chat"])
    #expect(rows.last?.key == ChatRow.encryptionNoticeKey)
  }

  @Test("no message id a peer picks can take the key of a row the list draws itself")
  func peerIdsNeverCollideWithRowKeys() {
    // A peer's id is any printable ASCII, so it can spell a fixed key
    let rows = buildChatRows(
      messages: [
        Self.message(id: ChatRow.encryptionNoticeKey, senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "date___today__", senderId: Self.aliceDid, timestamp: 2_000),
        Self.message(id: "system_encryption_notice", senderId: Self.aliceDid, timestamp: 3_000),
        Self.message(id: "system", senderId: "", timestamp: 4_000, type: .system),
      ],
      currentUserDid: Self.ownDid, showsEncryptionNotice: true)

    let keys = rows.map(\.key)
    // A lazy list does not allow a repeated key, so every key must differ
    #expect(Set(keys).count == keys.count)
    #expect(keys.contains(ChatRow.encryptionNoticeKey))
    #expect(rows.last == .encryptionNotice)
    #expect(Self.messageIds(rows).contains(ChatRow.encryptionNoticeKey))
  }

  @Test("an empty conversation shows the encryption notice alone")
  func encryptionNoticeOfAnEmptyChat() {
    let rows = buildChatRows(
      messages: [], currentUserDid: Self.ownDid, showsEncryptionNotice: true)

    #expect(rows == [.encryptionNotice])
  }

  @Test(
    "the new messages line stands above the first unread message, and nowhere without an anchor")
  func unreadDividerAboveTheFirstUnread() throws {
    let messages = [
      Self.message(id: "read", senderId: Self.aliceDid, timestamp: 1_000),
      Self.message(id: "first", senderId: Self.aliceDid, timestamp: 2_000),
      Self.message(id: "second", senderId: Self.aliceDid, timestamp: 3_000),
    ]

    let rows = buildChatRows(
      messages: messages, currentUserDid: Self.ownDid,
      unreadAnchor: UnreadAnchor(firstMessageId: "first", count: 2))

    // Newest first: the line follows the message it stands above
    let keys = rows.map(\.key)
    let line = try #require(keys.firstIndex(of: ChatRow.unreadDividerKey))
    #expect(keys[line - 1] == "msg_first")
    #expect(rows[line] == .unreadDivider(count: 2))
    #expect(
      !buildChatRows(messages: messages, currentUserDid: Self.ownDid).contains {
        $0.key == ChatRow.unreadDividerKey
      })
  }

  @Test("no notice is added unless it is asked for")
  func noNoticeByDefault() {
    let rows = buildChatRows(
      messages: [Self.message(id: "chat", senderId: Self.aliceDid, timestamp: 2_000)],
      currentUserDid: Self.ownDid)

    #expect(!rows.contains(.encryptionNotice))
  }

  @Test("an empty conversation produces no rows")
  func emptyConversation() {
    #expect(buildChatRows(messages: [], currentUserDid: Self.ownDid).isEmpty)
  }

  // MARK: Media summary

  @Test("a text message carries no media")
  func textCarriesNoMedia() throws {
    let rows = buildChatRows(
      messages: [Self.message(id: "text", senderId: Self.aliceDid, timestamp: 1_000)],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "text").media == nil)
  }

  @Test("an attachment message carries its items in item order, mapped for its side")
  func itemsInOrder() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "album", senderId: Self.aliceDid, timestamp: 1_000, type: .image,
          attachments: [
            Self.attachment(id: "first", index: 0, kind: .image, state: .remote),
            Self.attachment(id: "second", index: 1, kind: .file, state: .available),
          ]),
        Self.message(
          id: "mine", senderId: Self.ownDid, timestamp: 2_000, type: .file, status: .sending,
          attachments: [Self.attachment(id: "sent", index: 0, kind: .file, state: .uploading)]),
      ],
      currentUserDid: Self.ownDid)

    let album = try #require(try Self.row(rows, "album").media)
    #expect(album.items.map(\.id) == ["first", "second"])
    #expect(album.items.map(\.kind) == [.image, .file])
    #expect(
      album.items[0].actions.contains(.download), "the receiver may download the remote image")
    #expect(!album.canCancel, "nothing of the receiver's can be cancelled")
    #expect(album.items[0].messageId == "album")

    let mine = try #require(try Self.row(rows, "mine").media)
    #expect(mine.canCancel, "our own upload can be cancelled while the message is sending")
    #expect(mine.items.count == 1)
    #expect(mine.items[0].isOwn)
  }

  @Test("a sent attachment message offers no Cancel, since its descriptor has left")
  func sentOffersNoCancel() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "sent", senderId: Self.ownDid, timestamp: 1_000, type: .file, status: .sent,
          attachments: [Self.attachment(id: "uploaded", index: 0, kind: .file, state: .uploaded)]
        ),
        Self.message(
          id: "delivered", senderId: Self.ownDid, timestamp: 2_000, type: .image,
          status: .delivered,
          attachments: [
            Self.attachment(id: "picture", index: 0, kind: .image, state: .uploaded)
          ]),
      ],
      currentUserDid: Self.ownDid)

    for id in ["sent", "delivered"] {
      let media = try #require(try Self.row(rows, id).media)
      #expect(!media.canCancel, "\(id)")
      #expect(media.items.count == 1, "\(id)")
      #expect(!(media.items.first?.actions.contains(.cancel) ?? true), "\(id)")
    }
  }

  @Test(
    "a failed attachment message carries the reason the transfer layer knows, and a sending one none"
  )
  func failureReason() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "failed", senderId: Self.ownDid, timestamp: 1_000, type: .file, status: .failed,
          attachments: [Self.attachment(id: "a", index: 0, kind: .file, state: .failed)]),
        Self.message(
          id: "resent", senderId: Self.ownDid, timestamp: 2_000, type: .file, status: .sending,
          attachments: [Self.attachment(id: "b", index: 0, kind: .file, state: .uploading)]),
        Self.message(
          id: "unexplained", senderId: Self.ownDid, timestamp: 3_000, type: .file,
          status: .failed,
          attachments: [Self.attachment(id: "c", index: 0, kind: .file, state: .failed)]),
      ],
      currentUserDid: Self.ownDid,
      sendFailures: ["failed": .dailyLimit, "resent": .tooLarge])

    let failed = try #require(try Self.row(rows, "failed").media)
    #expect(failed.failure == .dailyLimit)
    #expect(failed.canCancel, "a failed message can still be cancelled")
    #expect(
      try #require(try Self.row(rows, "resent").media).failure == nil,
      "a resend under way has nothing to explain yet")
    #expect(
      try #require(try Self.row(rows, "unexplained").media).failure == nil,
      "a reason this process never recorded")
  }

  @Test("received items offer their export only where the conversation lets them out")
  func exportOnlyWhereAllowed() throws {
    let messages = [
      Self.message(
        id: "file", senderId: Self.aliceDid, timestamp: 1_000, type: .file,
        attachments: [Self.attachment(id: "doc", index: 0, kind: .file, state: .available)])
    ]

    let direct = buildChatRows(messages: messages, currentUserDid: Self.ownDid, canExport: true)
    let whistle = buildChatRows(messages: messages, currentUserDid: Self.ownDid, canExport: false)

    let offered = try #require(try Self.row(direct, "file").media)
    let kept = try #require(try Self.row(whistle, "file").media)
    #expect(offered.items.count == 1)
    #expect(offered.items.first?.actions.contains(.export) == true)
    #expect(kept.items.count == 1)
    #expect(kept.items.first?.actions.contains(.export) == false)
  }

  @Test("a caption travels as the row's content beside its media")
  func captionBesideMedia() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "captioned", senderId: Self.aliceDid, timestamp: 1_000, type: .image,
          attachments: [
            Self.attachment(id: "first", index: 0, kind: .image, state: .available)
          ])
      ],
      currentUserDid: Self.ownDid)

    let row = try Self.row(rows, "captioned")
    #expect(row.content == "Message body")
    #expect(try #require(row.media).items.count == 1)
  }
}
