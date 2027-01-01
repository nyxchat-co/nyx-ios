import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxData
@testable import NyxPersistence

/// Usage and deletion over the real encrypted database and temporary directories: what each chat
/// takes, what "delete media older than" and "clear this chat" remove, and what auto-delete never
/// touches. The port of nyx-android's `StorageRepositoryImplTest`, case for case under its names,
/// and then the cases iOS adds (a cancelled removal, the sort tie, a missing cache, the age of a
/// blob counted from its upload, a cancel that was refused).
@Suite(.timeLimit(.minutes(2)))
final class StorageRepositoryImplTests: Sendable {
  private static let day: Int64 = 24 * 60 * 60 * 1_000

  private let db: TestDatabase
  private let folder = TemporaryFolder("StorageRepositoryImplTests")
  private let noBackupDir: URL
  private let attachmentsDir: URL
  private let dbFile: URL
  private let cacheDir: URL
  private let outgoing = FakeOutgoingAttachments()
  private let repository: StorageRepositoryImpl
  private let packedRemoved = OSAllocatedUnfairLock(initialState: [String]())
  private let compactions = OSAllocatedUnfairLock(initialState: 0)

  private let now = 1_000 * StorageRepositoryImplTests.day
  private let old = 10 * StorageRepositoryImplTests.day
  private var recent: Int64 { now - Self.day }

  init() throws {
    db = try TestDatabase()
    noBackupDir = folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    attachmentsDir = noBackupDir.appending(path: "attachments", directoryHint: .isDirectory)
    cacheDir = folder.url.appending(path: "cache", directoryHint: .isDirectory)
    dbFile = folder.url.appending(path: "nyx_encrypted.db", directoryHint: .notDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    try Data(count: 1_000).write(to: dbFile)
    let dbFile = dbFile
    let cacheDir = cacheDir
    let outgoing = outgoing
    let packedRemoved = packedRemoved
    let compactions = compactions
    repository = StorageRepositoryImpl(
      attachmentStore: db.attachments, messageStore: db.messages,
      conversationStore: db.conversations,
      files: AttachmentFileStore(referencedFileNames: { [] }, directory: noBackupDir),
      footprint: StorageFootprint(databaseFiles: { [dbFile] }, cacheDirectories: { [cacheDir] }),
      transaction: GRDBTransactionRunner(database: db.database),
      outgoing: { outgoing }, clock: FixedClock(now: 1_000 * Self.day),
      removePacked: { id in packedRemoved.withLock { $0.append(id) } },
      compact: { compactions.withLock { $0 += 1 } })
  }

  private func conversation(
    _ id: String, _ name: String, status: ConversationStatus = .active,
    type: ConversationType = .group, isHidden: Bool = false
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: id, type: type, status: status, name: name, participants: [], unreadCount: 4,
        isHidden: isHidden))
  }

  private func message(
    _ id: String, _ conversationId: String, timestamp: Int64? = nil,
    status: MessageStatus = .delivered, type: String = "FILE", wireId: String? = nil
  ) async throws {
    try await db.messages.insertMessage(
      MessageRecord(
        id: id, wireId: wireId ?? id, conversationId: conversationId,
        senderId: "did:peer:2.Ez6LSpeer",
        content: "",
        timestamp: timestamp ?? old, status: status.rawValue, type: type))
  }

  @discardableResult
  private func item(
    _ id: String, _ messageId: String, state: TransferState = .available, length: Int64 = 100,
    peerDeleteState: String? = nil, peerFetchState: String? = nil, uploadedAt: Int64? = nil
  ) async throws -> URL {
    let file = try ciphertextFile(attachmentsDir, "\(id).nyxb", length)
    var record = testItem(
      id, messageId, state, localFile: file.lastPathComponent, blobId: "blob-\(id)",
      blobKey: Data(repeating: 1, count: 32), digest: Data(repeating: 2, count: 32),
      uploadedAt: uploadedAt)
    record.peerDeleteState = peerDeleteState
    record.peerFetchState = peerFetchState
    try await db.attachments.insertAttachments([record])
    return file
  }

  private func attachment(_ id: String) async throws -> AttachmentRecord? {
    try await db.attachments.getAttachment(id)
  }

  private func messageExists(_ id: String) async throws -> Bool {
    try await db.messages.getMessageById(id) != nil
  }

  private func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  private func owedCopy(_ messageId: String, _ status: MessageRecipientStatus) async throws {
    try await db.messages.insertRecipients([
      MessageRecipientRecord(
        messageId: messageId, recipientDid: "did:peer:2.Ez6LSa", status: status.rawValue,
        updatedAt: 0)
    ])
  }

  // MARK: - Usage

  @Test("totals split the database, the attachment files and the cache")
  func totalsSplit() async throws {
    try ciphertextFile(attachmentsDir, "a.nyxb", 300)
    try ciphertextFile(attachmentsDir, "b.nyxb", 200)
    try ciphertextFile(attachmentsDir, "b.nyxb.part", 50)
    try ciphertextFile(cacheDir, "image_cache/x", 40)
    try ciphertextFile(noBackupDir, "tmp/v.mp4", 10)

    let totals = try await repository.totals()

    #expect(totals.messagesBytes == 1_000)
    #expect(totals.mediaBytes == 550)
    #expect(totals.cacheBytes == 50)
    #expect(totals.totalBytes == 1_600)
  }

  @Test("totals are zero for what is not there: no attachments, cache or database file")
  func totalsOfNothing() async throws {
    try FileManager.default.removeItem(at: dbFile)
    try FileManager.default.removeItem(at: cacheDir)

    let totals = try await repository.totals()

    #expect(totals == StorageTotals(messagesBytes: 0, mediaBytes: 0, cacheBytes: 0))
  }

  @Test("chats are sorted by media size and carry their message count")
  func chatsSorted() async throws {
    try await conversation("small", "Small")
    try await conversation("big", "Big")
    try await conversation("empty", "Empty")
    try await message("s1", "small")
    try await item("si", "s1", length: 300)
    try await message("b1", "big")
    try await message("b2", "big")
    try await message("b3", "big")
    try await item("bi", "b1", length: 700)

    let chats = try await repository.chatUsages()

    #expect(chats.map(\.name) == ["Big", "Small"])
    #expect(chats[0].messageCount == 3)
    #expect(chats[0].mediaBytes == 700)
    #expect(chats[1].messageCount == 1)
    #expect(chats[1].mediaBytes == 300)
    #expect(try await repository.chatUsage(conversationId: "big")?.mediaBytes == 700)
    #expect(try await repository.chatUsage(conversationId: "missing") == nil)
  }

  @Test("a hidden chat is not in the chats list, whatever it holds")
  func hiddenChatIsLeftOut() async throws {
    try await conversation("shown", "Shown")
    try await conversation("hidden", "Hidden", isHidden: true)
    try await message("s1", "shown")
    try await item("si", "s1", length: 300)
    try await message("h1", "hidden")
    try await item("hi", "h1", length: 900)

    let chats = try await repository.chatUsages()

    #expect(chats.map(\.name) == ["Shown"])
  }

  @Test("chats of equal media are sorted by message count")
  func chatsSortedByCountOnATie() async throws {
    try await conversation("few", "Few")
    try await conversation("many", "Many")
    try await message("f1", "few")
    try await message("m1", "many")
    try await message("m2", "many")

    let chats = try await repository.chatUsages()

    #expect(chats.map(\.name) == ["Many", "Few"])
  }

  // MARK: - Delete media older than

  @Test(
    "deleting old media removes the files, keeps the rows and ends a received item past the mediator's retention expired"
  )
  func deletingOldMedia() async throws {
    try await conversation("c", "Chat")
    try await message("old", "c", timestamp: old)
    try await message("new", "c", timestamp: recent)
    let oldFile = try await item("old-item", "old", length: 120)
    let newFile = try await item("new-item", "new", length: 80)

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.days30.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 1)
    #expect(removal.bytes == 120)
    #expect(!exists(oldFile))
    #expect(exists(newFile))
    // Both messages stay
    #expect(try await messageExists("old"))
    #expect(try await messageExists("new"))
    // Older than the 30 days the mediator keeps a blob: nothing to fetch, so "no longer available"
    let removed = try #require(try await attachment("old-item"))
    #expect(removed.transferState == TransferState.expired.rawValue)
    #expect(removed.localFile == nil)
    #expect(removed.blobKey != nil)
    #expect(removed.blobId == "blob-old-item")
    #expect(try await attachment("new-item")?.transferState == TransferState.available.rawValue)
  }

  @Test("a received item the mediator still holds goes back to REMOTE, and our own settles expired")
  func receivedBackToRemoteOwnExpires() async throws {
    try await conversation("c", "Chat")
    try await message("received", "c", timestamp: recent)
    try await message("sent", "c", timestamp: recent, status: .sent)
    try await item("received-item", "received")
    try await item("sent-item", "sent", state: .uploaded)

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 2)
    let received = try #require(try await attachment("received-item"))
    #expect(received.transferState == TransferState.remote.rawValue)
    #expect(received.localFile == nil)
    #expect(received.blobKey != nil)
    // Ours is not downloaded again by anyone from here: expired, never a blank REMOTE tile
    let sent = try #require(try await attachment("sent-item"))
    #expect(sent.transferState == TransferState.expired.rawValue)
    #expect(sent.localFile == nil)
    #expect(try await repository.totals().mediaBytes == 0)
  }

  @Test("a received item whose blob is exactly as old as the retention is expired")
  func edgeOfRetentionExpires() async throws {
    try await conversation("c", "Chat")
    try await message(
      "edge", "c", timestamp: now - AppConstants.Attachments.blobRetention.wholeMilliseconds)
    try await item("edge-item", "edge")

    _ = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(try await attachment("edge-item")?.transferState == TransferState.expired.rawValue)
  }

  @Test("a received item counts its blob's age from its upload when it has one")
  func retentionCountsFromUpload() async throws {
    try await conversation("c", "Chat")
    // The message is old, but the blob was uploaded a day ago
    try await message("m", "c", timestamp: old)
    try await item("i", "m")
    var record = try #require(try await attachment("i"))
    record.uploadedAt = recent
    _ = try await db.attachments.updateAttachment(record)

    _ = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(try await attachment("i")?.transferState == TransferState.remote.rawValue)
  }

  @Test("only finished items are removed, whatever the other transfer states are")
  func onlyFinishedItemsAreRemoved() async throws {
    try await conversation("c", "Chat")
    let kept = TransferState.allCases.filter { $0 != .available && $0 != .uploaded }
    for state in kept {
      try await message("m-\(state.rawValue)", "c", timestamp: recent)
      try await item("i-\(state.rawValue)", "m-\(state.rawValue)", state: state)
    }

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 0)
    for state in kept {
      let row = try #require(try await attachment("i-\(state.rawValue)"))
      #expect(row.transferState == state.rawValue)
      #expect(row.localFile != nil)
    }
  }

  @Test("media of a group message with a recipient copy still owed stays")
  func owedGroupCopyKeepsMedia() async throws {
    try await conversation("c", "Chat")
    try await message("g", "c", timestamp: recent, status: .sent)
    let owed = try await item("gi", "g", state: .uploaded)
    try await owedCopy("g", .failed)

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 0)
    #expect(exists(owed))
  }

  @Test("deleting media of one chat leaves the other chats alone")
  func deletingMediaOfOneChat() async throws {
    try await conversation("a", "A")
    try await conversation("b", "B")
    try await message("ma", "a")
    try await message("mb", "b")
    try await item("ia", "ma")
    let other = try await item("ib", "mb")

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: "a")

    #expect(removal.items == 1)
    #expect(exists(other))
    #expect(try await attachment("ib")?.transferState == TransferState.available.rawValue)
  }

  @Test("media of a message still sending or failed, or owed a whistle delete, stays")
  func unsentOrOwedMediaStays() async throws {
    try await conversation("c", "Chat")
    try await message("sending", "c", status: .sending)
    try await message("failed", "c", status: .failed)
    try await message("owed", "c")
    let sending = try await item("i1", "sending", state: .uploaded)
    let failed = try await item("i2", "failed", state: .uploaded)
    let owed = try await item("i3", "owed", peerDeleteState: "PENDING")

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 0)
    #expect(exists(sending) && exists(failed) && exists(owed))
  }

  @Test(
    "a whistle source's own item keeps its protection from a clear until the organisation reported on it"
  )
  func whistleSourceItemIsNotRemovedBeforeTheOrganisationReported() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("unreported", "w", status: .sent)
    let unreported = try await item("u", "unreported", state: .uploaded, uploadedAt: recent)
    try await message("done", "w", status: .sent)
    let done = try await item(
      "d", "done", state: .uploaded, peerDeleteState: "DONE", peerFetchState: "FETCHED",
      uploadedAt: recent)

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    // The unfetched blob keeps its UPLOADED state and its file, so a clear keeps the message
    #expect(removal.items == 1)
    #expect(exists(unreported))
    #expect(try await attachment("u")?.transferState == TransferState.uploaded.rawValue)
    #expect(!exists(done))
    _ = try await repository.clearChat(conversationId: "w")
    #expect(try await messageExists("unreported"))
  }

  @Test("media removal takes a whistle source's item once the organisation refused it")
  func mediaRemovalTakesRefusedWhistleItem() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("refused", "w", status: .sent)
    let refused = try await item(
      "r", "refused", state: .uploaded, peerFetchState: "REFUSED", uploadedAt: recent)

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 1)
    #expect(!exists(refused))
    #expect(try await attachment("r")?.transferState == TransferState.expired.rawValue)
  }

  @Test("a removal cancelled part-way never leaves a settled row with its file still on disk")
  func cancelledRemovalLeavesNoSettledRowWithItsFile() async throws {
    try await conversation("c", "Chat")
    var files: [String: URL] = [:]
    for index in 0..<20 {
      try await message("m\(index)", "c")
      files["i\(index)"] = try await item("i\(index)", "m\(index)", length: 10)
    }
    let repository = repository
    let cutoff = MediaAge.all.cutoff(now: now)

    // When - cancelled as soon as it started
    let removal = Task { try await repository.removeMedia(olderThan: cutoff, conversationId: nil) }
    removal.cancel()
    _ = try? await removal.value

    // Then - every row that lost its file reference lost the file too
    for (id, file) in files {
      let row = try #require(try await attachment(id))
      if row.localFile == nil { #expect(!exists(file), "\(id) settled with its file left behind") }
    }
  }

  // MARK: - Clear this chat

  @Test("clearing a chat deletes its messages and media and keeps the conversation")
  func clearingDeletesMessagesAndMedia() async throws {
    try await conversation("a", "A")
    try await conversation("b", "B")
    try await message("a1", "a")
    try await message("a2", "a", timestamp: recent)
    try await message("b1", "b")
    let fileA = try await item("ia", "a1", length: 90)
    let fileB = try await item("ib", "b1")

    let cleared = try await repository.clearChat(conversationId: "a")

    #expect(cleared.messages == 2)
    #expect(cleared.mediaBytes == 90)
    #expect(try await !messageExists("a1"))
    #expect(try await !messageExists("a2"))
    #expect(try await attachment("ia") == nil)
    #expect(!exists(fileA))
    // The conversation stays, with nothing unread; the other chat is untouched
    #expect(try await db.conversations.getConversationById("a")?.unreadCount == 0)
    #expect(try await messageExists("b1"))
    #expect(exists(fileB))
    #expect(try await db.conversations.getConversationById("b")?.unreadCount == 4)
  }

  @Test("clearing a chat leaves a tombstone for each message but none for a line about the chat")
  func clearingTombstonesMessagesNotLines() async throws {
    try await conversation("a", "A")
    try await db.messages.insertMessage(
      MessageRecord(
        id: "local-1", wireId: "wire-1", conversationId: "a", senderId: "did:peer:2.Ez6LSpeer",
        content: "", timestamp: old, status: MessageStatus.delivered.rawValue, type: "FILE"))
    try await message("own-1", "a")
    try await db.messages.insertMessage(
      MessageRecord(
        id: "line-1", wireId: "line-1", conversationId: "a", senderId: "did:peer:2.Ez6LSpeer",
        content: "", timestamp: old, status: MessageStatus.delivered.rawValue,
        type: MessageType.system.rawValue))

    _ = try await repository.clearChat(conversationId: "a")

    let now = 1_000 * Self.day
    for (wireId, held) in [("wire-1", true), ("own-1", true), ("line-1", false)] {
      #expect(
        try await db.messages.isTombstoned(
          senderDid: "did:peer:2.Ez6LSpeer", wireId: wireId, now: now) == held, "\(wireId)")
    }
  }

  @Test("clearing a chat leaves a message still sending")
  func clearingLeavesSending() async throws {
    try await conversation("a", "A")
    try await message("done", "a")
    try await message("sending", "a", status: .sending)
    let inFlight = try await item("i", "sending", state: .encrypted)

    _ = try await repository.clearChat(conversationId: "a")

    #expect(try await !messageExists("done"))
    #expect(try await messageExists("sending"))
    #expect(exists(inFlight))
  }

  @Test("clearing a chat leaves a message with a recipient copy still owed")
  func clearingLeavesOwedCopy() async throws {
    try await conversation("a", "A")
    try await message("owed", "a", status: .sent)
    try await owedCopy("owed", .failed)
    try await message("done", "a")

    _ = try await repository.clearChat(conversationId: "a")

    #expect(try await messageExists("owed"))
    #expect(try await !messageExists("done"))
  }

  @Test("clearing a chat leaves an item whose whistle blob delete is pending")
  func clearingLeavesPendingWhistleDelete() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("owed", "w", status: .sent)
    let file = try await item("oi", "owed", state: .uploaded, peerDeleteState: "PENDING")

    _ = try await repository.clearChat(conversationId: "w")

    #expect(try await messageExists("owed"))
    #expect(exists(file))
  }

  @Test("clearing a whistle keeps our own items the organisation can still fetch")
  func clearingWhistleKeepsFetchableOwnItems() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("unreported", "w", status: .sent)
    try await item("u", "unreported", state: .uploaded, uploadedAt: recent)
    try await message("none", "w", status: .sent)
    try await item("n", "none", state: .uploaded, peerFetchState: "NONE", uploadedAt: recent)
    try await message("done", "w", status: .sent)
    try await item(
      "d", "done", state: .uploaded, peerDeleteState: "DONE", peerFetchState: "FETCHED",
      uploadedAt: recent)
    try await message("refused", "w", status: .sent)
    try await item(
      "r", "refused", state: .uploaded, peerFetchState: "REFUSED", uploadedAt: recent)
    try await message("old", "w", status: .sent)
    try await item(
      "o", "old", state: .uploaded,
      uploadedAt: now - AppConstants.Attachments.blobRetention.wholeMilliseconds - Self.day)

    _ = try await repository.clearChat(conversationId: "w")

    #expect(try await messageExists("unreported"))
    #expect(try await messageExists("none"))
    #expect(try await !messageExists("done"))
    // No fetch can follow a refusal or the mediator's retention
    #expect(try await !messageExists("refused"))
    #expect(try await !messageExists("old"))
  }

  @Test("clearing a chat cancels a failed message with items, so its uploaded blobs are deleted")
  func clearingCancelsFailedWithItems() async throws {
    try await conversation("a", "A")
    try await message("failed", "a", status: .failed)
    try await item("fi", "failed", state: .failed)
    try await message("failed-text", "a", status: .failed, type: "TEXT")
    outgoing.stub { $0.cancel = { _ in true } }

    let cleared = try await repository.clearChat(conversationId: "a")

    #expect(outgoing.calls == [.cancel("failed")])
    // The text message is a row delete, the failed one went through cancel (a fake here, so its
    // row stays)
    #expect(try await !messageExists("failed-text"))
    #expect(cleared.messages == 2)
  }

  @Test("clearing a chat counts no cancel the outgoing attachments refused")
  func clearingCountsOnlyCancelsThatWent() async throws {
    try await conversation("a", "A")
    try await message("failed", "a", status: .failed)
    try await item("fi", "failed", state: .failed)
    outgoing.stub { $0.cancel = { _ in false } }

    let cleared = try await repository.clearChat(conversationId: "a")

    #expect(cleared.messages == 0)
  }

  @Test("clearing a chat deletes the copy a sent item is encrypted again from")
  func clearingDeletesLocalCopy() async throws {
    try await conversation("a", "A")
    try await message("m", "a", status: .sent)
    let copy = try ciphertextFile(attachmentsDir, "copy.nyxb", 40)
    try await db.attachments.insertAttachments([
      testItem("ci", "m", .uploaded, sourceUri: copy.lastPathComponent)
    ])

    let cleared = try await repository.clearChat(conversationId: "a")

    #expect(!exists(copy))
    #expect(cleared.mediaBytes == 40)
  }

  @Test("clearing a chat removes the packed copy of each message it deletes, and compacts once")
  func clearingRemovesPackedCopies() async throws {
    try await conversation("a", "A")
    try await message("m1", "a")
    try await message("m2", "a")
    try await message("sending", "a", status: .sending)

    _ = try await repository.clearChat(conversationId: "a")

    #expect(packedRemoved.withLock { $0 }.sorted() == ["m1", "m2"])
    #expect(compactions.withLock { $0 } == 1)
  }

  @Test("clearing a chat that deletes nothing does not compact")
  func clearingNothingDoesNotCompact() async throws {
    try await conversation("a", "A")
    try await message("sending", "a", status: .sending)

    _ = try await repository.clearChat(conversationId: "a")

    #expect(compactions.withLock { $0 } == 0)
  }

  @Test("clearing a chat turns the quote of a deleted message into original not found")
  func clearingBlanksQuotes() async throws {
    try await conversation("a", "A")
    try await message("orig", "a")
    try await quoting("reply", "a", of: "orig", status: .sending)

    _ = try await repository.clearChat(conversationId: "a")

    #expect(try await quoteText("reply") == nil)
    #expect(try await db.messages.getMessageById("reply")?.replyQuote != nil)
  }

  @Test("clearing a chat blanks only the quotes of the messages it deletes, in one pass")
  func clearingBlanksOnlyQuotesOfDeleted() async throws {
    try await conversation("a", "A")
    try await conversation("b", "B")
    try await message("gone", "a")
    try await message("kept", "a", status: .sending)
    try await message("other-chat", "b")
    try await quoting("of-gone", "a", of: "gone", status: .sending)
    try await quoting("of-kept", "a", of: "kept", status: .sending)
    try await quoting(
      "of-gone-by-another", "a", of: "gone", status: .sending,
      quotedSender: "did:peer:2.Ez6LSother")
    try await quoting("of-other-chat", "b", of: "other-chat")

    _ = try await repository.clearChat(conversationId: "a")

    #expect(try await quoteText("of-gone") == nil)
    #expect(try await quoteText("of-kept") == "the original")
    #expect(try await quoteText("of-gone-by-another") == "the original")
    #expect(try await quoteText("of-other-chat") == "the original")
  }

  @Test("a quote of a deleted photo reads as text that is not found, as on Android")
  func clearingResetsQuoteKind() async throws {
    try await conversation("a", "A")
    try await message("orig", "a")
    try await quoting("reply", "a", of: "orig", status: .sending, kind: .image)

    _ = try await repository.clearChat(conversationId: "a")

    let row = try #require(try await db.messages.getMessageById("reply"))
    let quote = try #require(ReplyToCodec.decode(row.replyQuote))
    #expect(quote.kind == .text)
    #expect(quote.text == nil)
  }

  @Test("clearing a chat leaves the packed copy of a received message alone")
  func clearingKeepsReceivedPackedCopies() async throws {
    try await conversation("a", "A")
    try await message("ours", "a")
    try await db.messages.insertMessage(
      MessageRecord(
        id: "local-id", wireId: "wire-id", conversationId: "a", senderId: "did:peer:2.Ez6LSpeer",
        content: "", timestamp: old, status: MessageStatus.delivered.rawValue, type: "TEXT"))

    _ = try await repository.clearChat(conversationId: "a")

    #expect(try await messageExists("local-id") == false)
    #expect(packedRemoved.withLock { $0 } == ["ours"])
  }

  private func quoting(
    _ id: String, _ conversationId: String, of original: String, status: MessageStatus = .delivered,
    quotedSender: String = "did:peer:2.Ez6LSpeer", kind: ReplyKind = .text
  ) async throws {
    let quote = ReplyTo(id: original, senderId: quotedSender, kind: kind, text: "the original")
    try await db.messages.insertMessage(
      MessageRecord(
        id: id, wireId: id, conversationId: conversationId, senderId: "did:peer:2.Ez6LSpeer",
        content: "", timestamp: recent, status: status.rawValue, type: "TEXT",
        replyToMessageId: original, replyQuote: ReplyToCodec.encode(quote)))
  }

  private func quoteText(_ id: String) async throws -> String? {
    let row = try #require(try await db.messages.getMessageById(id))
    return try #require(ReplyToCodec.decode(row.replyQuote)).text
  }

  // MARK: - Compaction

  @Test("compacting vacuums only once the free pages hold half a megabyte")
  func compactionGate() async throws {
    try await db.database.compact()
    #expect(db.statements.count("VACUUM") == 0)

    try await db.database.write { connection in
      try connection.execute(sql: "CREATE TABLE filler (data BLOB)")
      try connection.execute(sql: "INSERT INTO filler VALUES (zeroblob(1048576))")
      try connection.execute(sql: "DELETE FROM filler")
    }
    try await db.database.compact()

    #expect(db.statements.count("VACUUM") == 1)
  }

  // MARK: - Auto-delete

  @Test("auto-delete takes old media first, then old messages, and respects every exclusion")
  func autoDeleteRespectsExclusions() async throws {
    try await conversation("c", "Chat")
    try await conversation("pending-whistle", "Whistle", status: .pending, type: .whistle)
    // Taken
    try await message("plain-old", "c")
    try await message("media-old", "c")
    let mediaFile = try await item("media-item", "media-old", length: 60)
    // Kept: newer than the cutoff
    try await message("recent", "c", timestamp: recent)
    // Kept: never sent and not delivered
    try await message("sending", "c", status: .sending)
    try await message("failed", "c", status: .failed)
    // Kept: system state the chat shows
    try await message("system", "c", type: "SYSTEM")
    // Kept: a whistle waiting to be accepted
    try await message("whistle", "pending-whistle")
    // Kept: a whistle blob the mediator is still owed a delete of
    try await message("owed", "c")
    let owedFile = try await item("owed-item", "owed", peerDeleteState: "PENDING")
    // Kept: an item still downloading
    try await message("downloading", "c")
    let downloadingFile = try await item("downloading-item", "downloading", state: .downloading)

    let cutoff = AutoDeletePeriod.days30.cutoff(now: now)!
    let result = try await repository.autoDelete(olderThan: cutoff)

    #expect(result.media.items == 1)
    #expect(result.media.bytes == 60)
    #expect(result.messages == 2)
    #expect(try await !messageExists("plain-old"))
    #expect(try await !messageExists("media-old"))
    #expect(!exists(mediaFile))
    #expect(try await attachment("media-item") == nil)
    for kept in ["recent", "sending", "failed", "system", "whistle", "owed", "downloading"] {
      #expect(try await messageExists(kept), "\(kept) must stay")
    }
    #expect(exists(owedFile) && exists(downloadingFile))
    // Never the conversation itself, and its unread count only comes down
    #expect(try await db.conversations.getConversationById("c") != nil)
    #expect(try await db.conversations.getConversationById("pending-whistle") != nil)
  }

  @Test("auto-delete keeps a message with a recipient copy still owed")
  func autoDeleteKeepsOwedCopy() async throws {
    try await conversation("c", "Chat")
    try await message("owed", "c", status: .sent)
    try await owedCopy("owed", .sending)

    _ = try await repository.autoDelete(olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    #expect(try await messageExists("owed"))
  }

  @Test("auto-delete keeps a whistle source's own item the organisation can still fetch")
  func autoDeleteKeepsFetchableWhistleItem() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("unreported", "w", status: .sent)
    let unreported = try await item("u", "unreported", state: .uploaded, uploadedAt: recent)
    try await message("done", "w", status: .sent)
    let done = try await item(
      "d", "done", state: .uploaded, peerDeleteState: "DONE", peerFetchState: "FETCHED",
      uploadedAt: recent)

    let result = try await repository.autoDelete(
      olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    // The unfetched blob keeps its message, its row and its file; the finished one goes
    #expect(result.messages == 1)
    #expect(try await messageExists("unreported"))
    #expect(exists(unreported))
    #expect(try await attachment("u")?.transferState == TransferState.uploaded.rawValue)
    #expect(try await !messageExists("done"))
    #expect(!exists(done))
  }

  @Test(
    "auto-delete takes a whistle source's item the organisation refused, expired or found corrupt")
  func autoDeleteTakesEndedWhistleItems() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    var files: [URL] = []
    for report in ["REFUSED", "EXPIRED", "CORRUPT"] {
      try await message(report, "w", status: .sent)
      files.append(
        try await item(
          report, report, state: .uploaded, peerFetchState: report, uploadedAt: recent))
    }

    let result = try await repository.autoDelete(
      olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    // No fetch and no blob delete can follow, so nothing keeps the message or the file on the phone
    #expect(result.messages == 3)
    for report in ["REFUSED", "EXPIRED", "CORRUPT"] {
      #expect(try await !messageExists(report))
    }
    #expect(files.allSatisfy { !exists($0) })
  }

  @Test(
    "auto-delete takes a whistle source's unreported item once the mediator no longer keeps its blob"
  )
  func autoDeleteTakesStaleWhistleItems() async throws {
    try await conversation("w", "Whistle", type: .whistle)
    try await message("stale", "w", status: .sent)
    let stale = try await item(
      "s", "stale", state: .uploaded,
      uploadedAt: now - AppConstants.Attachments.blobRetention.wholeMilliseconds - Self.day)
    try await message("unstamped", "w", status: .sent)
    let unstamped = try await item("n", "unstamped", state: .uploaded)

    let result = try await repository.autoDelete(
      olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    // Without an upload time the message's own time stands for it
    #expect(result.messages == 2)
    #expect(try await !messageExists("stale"))
    #expect(try await !messageExists("unstamped"))
    #expect(!exists(stale) && !exists(unstamped))
  }

  @Test("auto-delete still takes our own uploaded item of an ordinary chat")
  func autoDeleteTakesOrdinaryChatUploadedItem() async throws {
    try await conversation("c", "Chat")
    try await message("mine", "c", status: .sent)
    let file = try await item("m", "mine", state: .uploaded, peerDeleteState: nil)

    _ = try await repository.autoDelete(olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    #expect(try await !messageExists("mine"))
    #expect(!exists(file))
  }

  @Test("auto-delete clamps the unread count to what is left")
  func autoDeleteClampsUnread() async throws {
    try await conversation("c", "Chat")
    try await message("old-unread", "c")
    // A received message is held under a local id of its own, and that is what tells it apart
    try await message("new-unread", "c", timestamp: recent, wireId: "wire-new")

    _ = try await repository.autoDelete(olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    // Two non-READ messages were there, one is left: 4 unread was stale, 1 is the most it can be
    #expect(try await db.conversations.getConversationById("c")?.unreadCount == 1)
  }

  @Test("auto-delete removes the packed copy and blanks the quote of a message it deletes")
  func autoDeleteTidiesWhatPointsAtTheMessage() async throws {
    try await conversation("c", "Chat")
    try await message("orig", "c")
    try await quoting("reply", "c", of: "orig")

    _ = try await repository.autoDelete(olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    // The reply is newer than the cutoff, so it stays and loses only its snippet
    #expect(packedRemoved.withLock { $0 } == ["orig"])
    #expect(try await quoteText("reply") == nil)
    #expect(compactions.withLock { $0 } == 1)
  }

  @Test("deleting media frees the files of a note to self, which cannot be fetched again")
  func deletingMediaOfNoteToSelf() async throws {
    try await conversation("c", "Chat")
    try await message("m", "c")
    let file = try ciphertextFile(attachmentsDir, "self.nyxb", 90)
    try await db.attachments.insertAttachments([
      testItem(
        "self-item", "m", .available, localFile: file.lastPathComponent, blobId: "self-blob")
    ])

    let removal = try await repository.removeMedia(
      olderThan: MediaAge.all.cutoff(now: now), conversationId: nil)

    #expect(removal.items == 1)
    #expect(removal.bytes == 90)
    #expect(!exists(file))
    let row = try #require(try await attachment("self-item"))
    #expect(row.transferState == TransferState.expired.rawValue)
    #expect(row.localFile == nil)
    #expect(row.blobId == nil)
    #expect(compactions.withLock { $0 } == 1)
  }

  @Test("auto-delete deletes the copy a message it deletes is encrypted again from")
  func autoDeleteDeletesLocalCopy() async throws {
    try await conversation("c", "Chat")
    try await message("m", "c", status: .sent)
    let copy = try ciphertextFile(attachmentsDir, "copy.nyxb", 40)
    try await db.attachments.insertAttachments([
      testItem("ci", "m", .uploaded, sourceUri: copy.lastPathComponent)
    ])

    _ = try await repository.autoDelete(olderThan: AutoDeletePeriod.days30.cutoff(now: now)!)

    #expect(!exists(copy))
  }
}
