import Foundation
import GRDB
import NyxDomain
import Testing

@testable import NyxPersistence

/// The mailboxes the sweep dials first: those with something the person did that is newer than the
/// mailbox's last authentication.
@Suite(.timeLimit(.minutes(1)))
struct MailboxOwingStoreTests {
  static let box = "did:peer:2.EzBox"
  /// A queued leave of a member who names nobody: the columns a row needs.
  private static let leaveRow =
    "INSERT INTO group_leave_outbox (group_id, recipient_did, our_group_did, queued_at, erase)"
  private static let other = "did:peer:2.EzOtherBox"

  private let storage: StoreDatabase

  init() async throws {
    storage = try StoreDatabase()
    for (id, did) in [("chat-1", Self.box), ("chat-2", Self.other)] {
      try await storage.conversations.insertConversation(
        ConversationRecord(
          id: id, displayName: "",
          // Gson, which writes this column, escapes `=`
          participants: id == "chat-1" ? #"[{"userId":"did:peer:2.EzAna\u003d"}]"# : "[]",
          timestamp: 1, type: "DIRECT"))
      try await store.insert(
        MailboxRecord(
          did: did, conversation: id, wakeKey: Data(repeating: 2, count: 32), state: .active))
    }
    try await write("UPDATE mailboxes SET last_auth_at = 100")
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private func write(_ sql: String) async throws {
    try await storage.database.write { db in try db.execute(sql: sql) }
  }

  /// What the person did at `at`, in the chat of the first mailbox or from its DID.
  static let acts: [@Sendable (_ at: Int) -> String] = [
    { "INSERT INTO chat_delete_outbox VALUES ('\(box)', 'peer', \($0))" },
    { "\(leaveRow) VALUES ('g', 'peer', '\(box)', \($0), 0)" },
    { "INSERT INTO group_remove_outbox VALUES ('g', 'gone', 'peer', '\(box)', \($0))" },
    { "INSERT INTO group_invite_answer_outbox VALUES ('g', 'n', 'inviter', '\(box)', 'p', \($0))" },
    { "INSERT INTO group_roster_outbox VALUES ('chat-1', 'peer', \($0))" },
    {
      """
      INSERT INTO group_invites VALUES ('i', 'g', 'did:peer:2.EzAna=', 'ours', 'n', 'Ana', \($0), \
      'QUEUED', NULL)
      """
    },
    {
      "INSERT INTO message_control_outbox VALUES ('DELETE', 'chat-1', 's', 'w', 'peer', \($0), NULL, 0)"
    },
    {
      """
      INSERT INTO messages (id, wire_id, conversation_id, sender_id, content, timestamp, status, \
      type, wire_sender_id) VALUES ('m', 'w', 'chat-1', 's', '', \($0), 'FAILED', 'TEXT', 's')
      """
    },
    { copyForOurDevice(at: $0) },
    { list(to: "peer", at: $0, removal: RemovalTelling.atOnce) },
  ]

  static func list(to recipient: String, at: Int, removal: Int) -> String {
    """
    INSERT INTO message_control_outbox VALUES ('DEVICES', 'chat-1', '', '', '\(recipient)', \(at), \
    NULL, \(removal))
    """
  }

  /// A queued copy for another device of ours that keeps the mailbox it leaves from, its chat
  /// being gone.
  static func copyForOurDevice(at: Int) -> String {
    """
    INSERT INTO sync_outbox VALUES (7, 'd1', 'sent', 'chat-1', \
    '{"kept_our_did":"\(box)","kept_peer_did":"peer"}', \(at))
    """
  }

  @Test(
    "an act newer than the last authentication makes its mailbox owe, an older one does not",
    arguments: acts.indices)
  func newerActOwes(act: Int) async throws {
    try await write(Self.acts[act](50))
    #expect(try await store.owing(now: 1_000) == [])

    try await write(
      Self.acts[act](150).replacingOccurrences(of: "INSERT", with: "INSERT OR REPLACE"))

    #expect(try await store.owing(now: 1_000) == [Self.box])
  }

  @Test(
    "an act still queued after a few minutes makes its mailbox owe, whenever it last authenticated",
    arguments: acts.indices)
  func stuckActOwes(act: Int) async throws {
    let stuck = MailboxStore.owingStuckAfterMs
    try await write(Self.acts[act](50))

    #expect(try await store.owing(now: 50 + stuck - 1) == [])
    #expect(try await store.owing(now: 50 + stuck) == [Self.box])
  }

  @Test(
    "a DID with a chat delete, a leave, a removal or a copy still to leave from it is not closed yet",
    arguments: [0, 1, 2, 8])
  func queuedFrameHoldsItsDid(act: Int) async throws {
    #expect(try await !store.owesFrames(from: Self.box))

    try await write(Self.acts[act](50))

    #expect(try await store.owesFrames(from: Self.box))
    #expect(try await !store.owesFrames(from: Self.other))
  }

  @Test("a leave that waits for its time makes its mailbox owe from that time")
  func delayedLeaveOwesAtItsTime() async throws {
    try await write("\(Self.leaveRow) VALUES ('g', 'peer', '\(Self.box)', 50, 0)")
    try await write("INSERT INTO group_leave_delay VALUES ('g', '\(Self.box)', 500)")

    #expect(try await store.owing(now: 499) == [])
    #expect(try await store.owing(now: 500) == [Self.box])
  }

  @Test("a list that waits for a frame, or for a contact's computer, makes no mailbox owe")
  func waitingListOwesNothing() async throws {
    try await write(
      """
      INSERT INTO devices (root_did, device_did, ik) VALUES \
      ('did:peer:2.EzAna', 'did:peer:2.EzAnasLaptop', x'01')
      """)
    try await write(Self.list(to: "peer", at: 150, removal: RemovalTelling.quiet))
    try await write(
      Self.list(to: "did:peer:2.EzAnasLaptop", at: 150, removal: RemovalTelling.atOnce))

    #expect(try await store.owing(now: 1_000) == [])
  }

  @Test("a report queued for a link pair leaves the pair's turn in the sweep where it was")
  func linkPairKeepsItsTurn() async throws {
    let link = "did:peer:2.EzLink"
    try await store.insert(
      MailboxRecord(
        did: link, conversation: nil, wakeKey: Data(repeating: 3, count: 32), state: .active))
    try await write(
      """
      INSERT INTO own_devices VALUES ('d1', 'Laptop', 'ios', 0, '\(link)', 'did:peer:2.EzPeer')
      """)
    try await write("INSERT INTO sync_outbox VALUES (1, 'd1', 'device-keys', NULL, '{}', 150)")

    #expect(try await store.owing(now: 1_000) == [])
  }

  @Test("a message kept for a device that has no DID in the chat yet makes no mailbox owe")
  func keptRelayOwesNothing() async throws {
    try await write(
      """
      INSERT INTO sync_outbox VALUES (8, 'd1', 'recv', 'chat-1', \
      '{"t":"recv","conv":"chat-1","inner":{"id":"m1"}}', 150)
      """)

    // Neither as news nor as something stuck: filing the device's DID dials nothing
    #expect(try await store.owing(now: 1_000) == [])
    #expect(try await store.owing(now: 150 + 2 * MailboxStore.owingStuckAfterMs) == [])
    #expect(try await !store.owesFrames(from: Self.box))
  }

  @Test("a closed mailbox a copy for our other device leaves from is dialled, and not closed first")
  func keptCopyHoldsTheClose() async throws {
    for (did, closeAt) in [(Self.box, 10), (Self.other, 20)] {
      try await write(
        "UPDATE mailboxes SET state = 'closed', close_at = \(closeAt) WHERE did = '\(did)'")
    }
    try await write(Self.copyForOurDevice(at: 150))

    #expect(try await store.sweepable().map(\.did) == [Self.box])
    #expect(try await store.closeDue(now: 30)?.did == Self.other)
  }

  @Test("an act dated after now, as after a clock set back, makes no mailbox owe")
  func futureOwesNothing() async throws {
    try await write(Self.acts[0](150))

    #expect(try await store.owing(now: 149) == [])
    #expect(try await store.owing(now: 150) == [Self.box])
  }

  @Test("what every chat is owed at once, such as a new name, makes no mailbox owe")
  func nameOwesNothing() async throws {
    try await write(
      "INSERT INTO message_control_outbox VALUES ('PROFILE_NAME', 'chat-1', '', '', 'peer', 150, NULL, 0)"
    )

    #expect(try await store.owing(now: 1_000) == [])
  }
}
