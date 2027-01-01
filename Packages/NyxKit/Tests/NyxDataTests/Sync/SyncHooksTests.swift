import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A `SyncRecording` that writes down what it was told.
final class RecordingSync: SyncRecording {
  func tellLevel(_ level: String) async {}

  private let lines = OSAllocatedUnfairLock(initialState: [String]())

  private let refuses = OSAllocatedUnfairLock(initialState: false)

  var calls: [String] { lines.withLock { $0 } }

  /// Whether a removal cannot be written down.
  var failing: Bool {
    get { refuses.withLock { $0 } }
    set { refuses.withLock { $0 = newValue } }
  }

  // Marked where the caller's task is cancelled: a recorder that reads the database would fail
  private func add(_ line: String) {
    let told = Task.isCancelled ? "\(line) (cancelled)" : line
    lines.withLock { $0.append(told) }
  }

  private let times = OSAllocatedUnfairLock(initialState: [Int64?]())

  /// The `sentAt` of every `sent`, in order.
  var sentTimes: [Int64?] { times.withLock { $0 } }

  func sent(conversationId: String, inner: String, sentAt: Int64?) async {
    times.withLock { $0.append(sentAt) }
    let type = (try? JSONObject(parsing: inner))?.optString("type", fallback: "") ?? ""
    add("sent \(conversationId) \(type.split(separator: "/").last ?? "")")
  }

  func read(conversationId: String, until: Int64, wireIds: [String]) async {
    add("read \(conversationId) \(until) \(wireIds.joined(separator: ","))")
  }

  func conversationChanged(_ conversationId: String) async { add("conv \(conversationId)") }

  func conversationChanged(_ conversationId: String, sharingStopped: Bool, unread: Bool?) async {
    let act = sharingStopped ? "sharing-off" : "unread=\(unread ?? false)"
    add("conv \(conversationId) \(act)")
  }

  func pictureChanged(conversationId: String?) async { add("picture \(conversationId ?? "own")") }

  func localDelete(conversationId: String, wireIds: [String]) async {
    add("local-delete \(conversationId) \(wireIds.count)")
  }

  func chatDeleting(conversationId: String) async { add("chat-deleting \(conversationId)") }
  func chatDeleted(conversationId: String) async { add("chat-deleted \(conversationId)") }
  func chatEnded(conversationId: String, moved: Bool) async {
    add("ended \(conversationId) moved=\(moved)")
  }

  func memberRemoved(groupId: String, memberDid: String, heard: HeardAction?) async throws {
    if failing { throw TestFailure("disk") }
    add("removed \(memberDid) \(heard?.id ?? "-")")
  }

  func groupLeft(groupId: String, erase: Bool, heard: HeardAction?) async {
    add("left \(groupId) erase=\(erase) \(heard?.id ?? "-")")
  }

  func leaving(groupId: String, erase: Bool, heard: HeardAction?, successor: String?) async {
    let heir = successor.map { " to=\($0)" } ?? ""
    add("leaving \(groupId) erase=\(erase) \(heard?.id ?? "-")\(heir)")
    await whileLeaving.withLock { $0 }?()
  }

  /// What happens while a leave tells the other devices.
  let whileLeaving = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  let leaves = OSAllocatedUnfairLock(initialState: [QueuedLeave]())

  func queuedLeaves() async throws -> [QueuedLeave] { leaves.withLock { $0 } }

  /// What happens while a member list is written down.
  let whileListing = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  func rosterSent(groupId: String, envelope: String) async {
    add("roster \(groupId)")
    await whileListing.withLock { $0 }?()
  }

  func flushChat(_ conversationId: String) async { add("flush \(conversationId)") }

  func flush(mailbox did: String, authenticatedAt: Int64) async { add("flush mailbox") }

  func sessionReady(ourDid: String, peerDid: String) async { add("session \(peerDid)") }

  func levelPicked() async { add("level picked") }

  func settingsChanged(name: String?, level: String?) async {
    add("settings \(name ?? "-") \(level ?? "-")")
  }

  func flush() async { add("flush") }
}

/// The calls the repositories make to the sync outbox: a message that settled, a chat that was
/// read, changed or deleted for everyone.
@Suite(.timeLimit(.minutes(1)))
struct SyncHooksTests {
  private static let chat = "conversation-1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"

  private let harness: MessageHarness
  private let sync = RecordingSync()

  init() async throws {
    harness = try MessageHarness()
    harness.repository.setSyncRecorder(sync)
    try await harness.db.insert(
      conversationRecord(
        id: Self.chat, name: "Ana",
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], unreadCount: 2, timestamp: 1_000))
  }

  private func incoming(_ id: String, at: Int64) async throws {
    try await harness.db.store(
      message(id, in: Self.chat, from: Self.peer, at: at, status: .delivered))
  }

  @Test("reading some messages tells the newest one as the read marker, and names them")
  func readSome() async throws {
    try await incoming("m1", at: 300)
    try await incoming("m2", at: 700)

    try await harness.repository.markMessagesAsRead(
      conversationId: Self.chat, messageIds: ["m2", "m1"])

    #expect(sync.calls == ["read \(Self.chat) 700 m1,m2"])
  }

  @Test("while the history is still to come, the count loses only what was read now")
  func readBeforeTheHistory() async throws {
    // Two unread by the count, one of them not here yet
    try await incoming("m1", at: 300)
    harness.repository.setHistoryOwed { true }

    try await harness.repository.markMessagesAsRead(
      conversationId: Self.chat, messageIds: ["m1"])
    try await harness.repository.markMessagesAsRead(
      conversationId: Self.chat, messageIds: ["m1"])

    #expect(try await harness.db.status(of: "m1") == "READ")
    let chat = try await harness.db.conversations.getConversationById(Self.chat)
    #expect(chat?.unreadCount == 1)
    #expect(sync.calls == ["read \(Self.chat) 300 m1"])
  }

  @Test("opening the chat tells a read marker only when something was unread")
  func readAll() async throws {
    try await harness.repository.markConversationAsRead(conversationId: Self.chat)
    #expect(sync.calls.isEmpty)

    try await incoming("m2", at: 700)
    try await incoming("m1", at: 300)
    try await harness.repository.markConversationAsRead(conversationId: Self.chat)
    #expect(sync.calls.count == 1 && sync.calls[0].hasPrefix("read \(Self.chat) "))
    #expect(sync.calls.first?.hasSuffix(" m1,m2") == true)
  }

  @Test("pin, mute and archive of chats tell each chat's state")
  func chatState() async throws {
    try await harness.repository.setConversationsPinned(
      conversationIds: [Self.chat], pinned: true)
    try await harness.repository.setConversationsArchived(
      conversationIds: [Self.chat], archived: true)

    #expect(sync.calls == ["conv \(Self.chat)", "conv \(Self.chat)"])
  }

  @Test("a mark as unread, and its removal, are told with the state of the chat")
  func markedUnread() async throws {
    try await harness.repository.setConversationsMarkedUnread(
      conversationIds: [Self.chat], unread: true)
    try await harness.repository.setConversationsMarkedUnread(
      conversationIds: [Self.chat], unread: false)

    #expect(sync.calls == ["conv \(Self.chat) unread=true", "conv \(Self.chat) unread=false"])
  }

  @Test("a mark as unread is told when the screen that made it is gone")
  func markedUnreadThoughCancelled() async throws {
    let repository = harness.repository

    try await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await repository.setConversationsMarkedUnread(
        conversationIds: [Self.chat], unread: true)
    }.value

    #expect(sync.calls == ["conv \(Self.chat) unread=true"])
  }

  @Test("a block sends what the chat owes without waiting for a frame of it")
  func blockIsSent() async throws {
    try await harness.repository.setConversationBlocked(conversationId: Self.chat, blocked: true)

    #expect(sync.calls == ["conv \(Self.chat)", "flush \(Self.chat)"])
  }

  private func other(_ id: String, status: ConversationStatus) async throws {
    try await harness.db.insert(
      conversationRecord(
        id: id, status: status, name: "Ana",
        participants: [
          participant(Self.ours + id, "Me", isCurrentUser: true),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ]))
  }

  @Test("a chat that ends while it waits, or is folded into another, is told as ended")
  func endedChats() async throws {
    for id in ["deleted", "sibling", "unsent"] { try await other(id, status: .pending) }
    try await other("folded", status: .active)
    try await other("moved", status: .active)
    try await harness.db.store(
      message("m9", in: "moved", from: Self.peer, at: 10, status: .delivered))

    try await harness.repository.deleteConversation("deleted", forEveryone: false)
    _ = try await harness.repository.removePendingDirectConversation(
      "sibling", moveMessagesTo: Self.chat)
    _ = try await harness.repository.removeEmptyPendingDirect("unsent")
    _ = try await harness.repository.foldDirectConversation("folded", into: Self.chat)
    _ = try await harness.repository.foldDirectConversation("moved", into: Self.chat)

    #expect(
      sync.calls.filter { $0.hasPrefix("ended") } == [
        "ended deleted moved=false", "ended sibling moved=false", "ended unsent moved=false",
        "ended folded moved=false", "ended moved moved=true",
      ])
  }

  @Test("a chat folded into another tells the state of the one that stays, and a moved picture")
  func foldReports() async throws {
    try await other("plain", status: .active)
    try await other("pictured", status: .active)
    let contacts = ContactRepositoryImpl(
      contactStore: harness.db.contacts, conversationStore: harness.db.conversations)
    contacts.setSyncRecorder(sync)
    try await contacts.setPicture(conversationId: "pictured", jpeg: Data([1]))

    _ = try await harness.repository.foldDirectConversation("plain", into: Self.chat)
    _ = try await harness.repository.foldDirectConversation("pictured", into: Self.chat)

    #expect(
      sync.calls.filter { $0.hasPrefix("conv") || $0.hasPrefix("picture") } == [
        "picture pictured", "conv \(Self.chat)", "conv \(Self.chat)", "picture \(Self.chat)",
      ])
  }

  @Test("a plain delete of a chat tells the other devices nothing")
  func plainChatDelete() async throws {
    try await harness.repository.deleteConversation(Self.chat, forEveryone: false)
    #expect(sync.calls.isEmpty)
  }

  @Test("a delete for everyone of an active direct chat tells the other devices")
  func chatDeleteForEveryone() async throws {
    try await harness.repository.deleteConversation(Self.chat, forEveryone: true)

    #expect(sync.calls == ["chat-deleting \(Self.chat)", "chat-deleted \(Self.chat)"])
  }

  @Test("a text that settled as sent is told once, as a message of the chat")
  func settledText() async throws {
    let sent = message("m-out", in: Self.chat, from: Self.ours, at: 2_000)
    try await harness.db.store(sent)

    _ = try await harness.repository.settle(sent, to: .sent)

    #expect(sync.calls == ["sent \(Self.chat) message"])
  }

  @Test("a message that failed tells nothing")
  func settledFailed() async throws {
    let sent = message("m-out", in: Self.chat, from: Self.ours, at: 2_000)
    try await harness.db.store(sent)

    _ = try await harness.repository.settle(sent, to: .failed)

    #expect(sync.calls.isEmpty)
  }
}
