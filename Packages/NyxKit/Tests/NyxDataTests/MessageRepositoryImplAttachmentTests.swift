import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxData

/// The descriptor dispatch of `MessageRepositoryImpl` (`docs/protocols/attachments.md`, "On the
/// device" step 4) over the real tables: the descriptor of the uploaded items goes as the body
/// under the message's id, sent like a text of its conversation and never backed up; in a group
/// each member that cannot take it gets the fallback text under the same id. Also what the stale
/// sweep, a resend within and past the replay window, a group replay, and a message or conversation
/// delete do with an attachment message.
///
/// nyx-android's `MessageRepositoryImplAttachmentTest`, case for case. The repository takes the
/// real `RoomOutgoingAttachments` over the test tables, as there.
/// Android hands `RoomOutgoingAttachments` a mocked `TransferManager`; a final class here, so
/// `StubbedTransfers` stubs the five calls `RoomOutgoingAttachments` forwards to the transfer layer
/// (`replayOf`, `resumeClaimed`, `resendAsNew`, `cancel`, `failForLostSource`) with Android's
/// stubs and hands every other call to the real one. The cases past the replay window run the
/// real `TransferManager`, as Android's `realTransfers` does.
@Suite(.timeLimit(.minutes(1)))
final class MessageRepositoryImplAttachmentTests: Sendable {
  static let directID = "direct-1"
  static let groupID = "group-1"
  static let whistleID = "whistle-1"
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let ourDID = "did:peer:2.Ez6LSourPairwise"
  static let bobDID = "did:peer:2.Ez6LSbobPairwise"
  static let ourGroupDID = "did:peer:2.Ez6LSourGroup"
  static let carolDID = "did:peer:2.Ez6LScarolGroup"
  static let daveDID = "did:peer:2.Ez6LSdaveGroup"
  static let erinDID = "did:peer:2.Ez6LSerinGroup"
  static let day: Int64 = 86_400_000
  static let socketDID = "did:peer:2.EzSocketDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let attachmentType = "https://didcomm.org/navia-media/1.0/attachment"
  static let fallbackLine =
    "Sent a file that couldn't be delivered to this device. Updating Nyx may help."
  static let padded: Int64 = 30_720
  static let cameraVideoURI = "file:///data/user/0/com.nyx.nyxchat/no_backup/tmp/3f1c2a.mp4"
  static let key = Data(repeating: 1, count: 32)
  static let digest = Data(repeating: 2, count: 32)

  let db: TestDatabase
  let folder = TemporaryFolder()
  let navia = FakeMessageNavia()
  let socket = FakeWebSocketRepository(connected: true)
  let whistleWire = FakeWhistleWire()
  let groups = FakeGroupRepository()
  let correlator = ControlCorrelator()
  let sources = FakeAttachmentSources()
  let files: AttachmentFileStore
  let store: TransferStore
  let transfers: StubbedTransfers
  let repository: MessageRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    files = AttachmentFileStore(referencedFileNames: { [] }, directory: folder.url)
    store = TransferStore(
      attachmentStore: AttachmentStore(database: db.database), messageStore: db.messages,
      deviceStore: nil, transaction: GRDBTransactionRunner(database: db.database),
      atMaximum: { false })
    transfers = StubbedTransfers(store: store)
    repository = Self.repository(
      db: db, navia: navia, socket: socket, whistleWire: whistleWire, groups: groups,
      outgoing: transfers)
    transfers.inner = room(transfers: { throw TestFailure("the transfer layer is stubbed") })

    navia.answer { pack in "forward:\(pack.to)" }
    groups.stub {
      $0.getOurGroupDid = { groupId in groupId == Self.groupID ? Self.ourGroupDID : nil }
      $0.getOtherMemberDids = { _ in [Self.carolDID, Self.daveDID] }
    }

    try await db.insert(
      Self.pairwise(Self.directID, .direct), Self.pairwise(Self.whistleID, .whistle),
      Self.group())
  }

  /// The repository over the test tables, with `outgoing` as its attachment side.
  static func repository(
    db: TestDatabase, navia: FakeMessageNavia, socket: FakeWebSocketRepository,
    whistleWire: FakeWhistleWire, groups: FakeGroupRepository,
    outgoing: any OutgoingAttachments
  ) -> MessageRepositoryImpl {
    return MessageRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      groupMemberStore: db.groupMembers, groupInviteStore: db.groupInvites,
      groupRosterOutboxStore: db.groupRosterOutbox,
      chatDeleteOutboxStore: db.chatDeleteOutbox, contactStore: db.contacts,
      callStore: db.calls, navia: navia,
      webSocketRepository: socket,
      groupRepository: groups, transaction: GRDBTransactionRunner(database: db.database),
      mediatorAuthAdvertiser: FakeMediatorAdvertising(), whistleWire: whistleWire,
      outgoingAttachments: outgoing,
      clock: ManualClock(wallMillis: 1_700_000_000_000), log: NyxLog(.chat))
  }

  /// The rows' side of the send path over the test tables, with `transfers` as its transfer layer.
  private func room(transfers: @escaping @Sendable () throws -> TransferManager)
    -> RoomOutgoingAttachments
  {
    return RoomOutgoingAttachments(
      attachmentStore: AttachmentStore(database: db.database), sources: sources, files: files,
      transfers: transfers,
      fallbackLine: { kind in kind == .file ? Self.fallbackLine : "other" })
  }

  /// The repository over the real transfer layer, the local clock at `now`, its jobs recorded by
  /// `scheduler`: Android's `repository(realTransfers(now, scheduler))`.
  func realTransfers(now: Int64, scheduler: FakeTransferScheduler) -> MessageRepositoryImpl {
    let store = store
    let tapped = TappedDownloads()
    let failures = TransferFailures()
    let socket = socket
    let runner = TransferRunner(
      session: FakeSessionUsable(), store: { store },
      preparer: { throw TestFailure("no preparation") },
      uploader: { throw TestFailure("no upload") },
      dispatch: { throw TestFailure("no dispatch") }, webSocketRepository: { socket },
      downloads: { throw TestFailure("no downloads") },
      downloader: { throw TestFailure("no downloads") }, tapped: tapped, failures: failures)
    let manager = TransferManager(
      scheduler: scheduler, runner: { runner }, store: { store },
      downloads: { throw TestFailure("no downloads") },
      autoDownloads: { throw TestFailure("no automatic downloads") }, tapped: tapped,
      grants: { throw TestFailure("no grants") },
      blobDeletes: { throw TestFailure("no blob deletes") }, files: files,
      exports: FakeExportDirectory(directory: folder.url.appending(path: "cache")),
      sources: sources, failures: failures, session: FakeSessionUsable(),
      triggers: AsyncStream { $0.finish() }, clock: { now }, visible: { true },
      connected: { true }, watchdogClock: ContinuousClock())
    return Self.repository(
      db: db, navia: navia, socket: socket, whistleWire: whistleWire, groups: groups,
      outgoing: room(transfers: { manager }))
  }

  func session(_ features: MediatorFeature...) {
    correlator.onAuthenticated(
      connectionID: 1, session: MediatorSession(nonce: Self.nonce, features: Set(features)))
  }

  /// Each plaintext packed for a recipient, in order.
  var packed: [FakeMessageNavia.Pack] { navia.packs }

  /// Each plaintext packed, by recipient.
  var byRecipient: [String: JSONObject] {
    Dictionary(packed.map { ($0.to, $0.envelope) }, uniquingKeysWith: { _, last in last })
  }

  /// The frames written one at a time, in order.
  var sentMessages: [String] {
    socket.calls.compactMap { call in
      switch call {
      case .sendRouted(let frame), .sendRoutedUnconfirmed(let frame): return frame.frame
      default: return nil
      }
    }
  }

  var attachments: AttachmentStore { AttachmentStore(database: db.database) }

  var attachmentsDir: URL { folder.url.appending(path: "attachments") }

  func uploadedMessage(
    _ conversationId: String, status: MessageStatus = .sending, caption: String = "The second page"
  ) async throws {
    try await db.store(Self.message(conversationId, status, caption))
    try await attachments.insertAttachments([Self.uploadedItem()])
  }

  static func uploadedItem() -> AttachmentRecord {
    testItem(
      itemID, messageID, .uploaded, size: 30_000, paddedSize: padded, localFile: "a.nyxb",
      blobId: testBlobID, blobKey: key, digest: digest, uploadedAt: 1)
  }

  func status() async throws -> String? {
    try await db.status(of: Self.messageID)
  }

  /// The items of the one descriptor packed.
  private func packedItems() throws -> JSONArray {
    let pack = try #require(packed.count == 1 ? packed.first : nil)
    return try #require(pack.envelope.optJSONObject("body")?.optJSONArray("items"))
  }

  // MARK: - direct

  @Test(
    "should send the descriptor of the uploaded items as the body, under the message id and never backed up"
  )
  func sendsDescriptor() async throws {
    // Given
    session(.push, .blob)
    try await uploadedMessage(Self.directID)

    // When
    let sent = try await repository.dispatchUploaded(Self.messageID)

    // Then - one frame for Bob: the descriptor, with the caption and the item
    #expect(sent?.status == .sent)
    #expect(try await status() == MessageStatus.sent.rawValue)
    let pack = try #require(packed.count == 1 ? packed.first : nil)
    #expect(pack.to == Self.bobDID)
    #expect(pack.id == Self.messageID)
    #expect(pack.type == Self.attachmentType)
    let body = try #require(pack.envelope.optJSONObject("body"))
    #expect(body.optLong("v") == 1)
    #expect(body.optString("text") == "The second page")
    let item = try #require(body.optJSONArray("items")?.optJSONObject(0))
    #expect(item.optString("kind") == "file")
    #expect(item.optString("blob") == testBlobID)
    #expect(item.optString("alg") == "nyx-blob-1")
    #expect(item.optString("key") == Base64Url.encode(Self.key))
    #expect(item.optString("digest") == Base64Url.encode(Self.digest))
    #expect(item.optLong("size") == 30_000)
    #expect(item.optLong("padded_size") == Self.padded)
    // ...as the one frame written, and no packed copy in the Navia store
    #expect(sentMessages == ["forward:\(Self.bobDID)"])
    #expect(navia.inserts.isEmpty)
    // ...while the row keeps the caption in content
    #expect(try await db.messages.getMessageById(Self.messageID)?.content == "The second page")
  }

  @Test("should send a voice note's descriptor with its duration and waveform")
  func sendsVoiceDescriptor() async throws {
    // Given - the item and preview the voice path stores, uploaded
    session(.push, .blob)
    try await db.store(Self.message(Self.directID, .sending, ""))
    var voice = Self.uploadedItem()
    voice.kind = AttachmentKind.voice.rawValue
    voice.mediaType = "audio/mp4"
    voice.filename = nil
    voice.durationMs = 7_400
    try await attachments.insertAttachments([voice])
    try await attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: Self.itemID, waveform: Data([4, 80, 160])))

    // When
    let sent = try await repository.dispatchUploaded(Self.messageID)

    // Then - an item the receivers' table takes: kind, type, duration and waveform
    #expect(sent?.status == .sent)
    let pack = try #require(packed.count == 1 ? packed.first : nil)
    let body = try #require(pack.envelope.optJSONObject("body"))
    #expect(body["text"] == nil)
    let item = try #require(body.optJSONArray("items")?.optJSONObject(0))
    #expect(item.optString("kind") == "voice")
    #expect(item.optString("media_type") == "audio/mp4")
    #expect(item.optLong("duration_ms") == 7_400)
    #expect(item.optString("waveform") == Base64Url.encode(Data([4, 80, 160])))
    #expect(item["filename"] == nil)
  }

  @Test("should send nothing for a message that is no longer SENDING")
  func sendsNothingWhenSettled() async throws {
    // Given - a receipt settled it already
    try await uploadedMessage(Self.directID, status: .delivered)

    // When
    let returned = try await repository.dispatchUploaded(Self.messageID)

    // Then
    #expect(returned?.status == .delivered)
    #expect(packed.isEmpty)
  }

  // MARK: - whistle threads

  @Test("should send a whistle attachment's descriptor on the whistle account's own link only")
  func whistleDescriptorGoesOnItsLink() async throws {
    // Given an uploaded item of a whistle message
    session(.push, .blob)
    try await db.store(Self.message(Self.whistleID, .sending, ""))
    try await attachments.insertAttachments([Self.uploadedItem()])
    whistleWire.carry(Self.ourDID, up: true)

    // When
    let sent = try await repository.dispatchUploaded(Self.messageID)

    // Then the descriptor went on the account's link, and nothing was packed or written on the
    // main socket
    #expect(sent?.status == .sent)
    let frame = try #require(whistleWire.sent.first)
    #expect(whistleWire.sent.count == 1)
    #expect(frame.whistleDid == Self.ourDID)
    #expect(frame.to == Self.bobDID)
    #expect(
      try JSONObject(parsing: frame.envelope).optString("type") == DIDCommType.attachment.rawValue)
    #expect(packed.isEmpty)
    #expect(sentMessages.isEmpty)
  }

  @Test("should leave a whistle attachment's message sending when its link is down")
  func whistleDescriptorWaitsForItsLink() async throws {
    // Given the account's link is not up
    session(.push, .blob)
    whistleWire.answer = .notConnected
    try await db.store(Self.message(Self.whistleID, .sending, ""))
    try await attachments.insertAttachments([Self.uploadedItem()])

    // When
    let sent = try await repository.dispatchUploaded(Self.messageID)

    // Then the row waits for the link, and nothing went on the main socket
    #expect(sent?.status == .sending)
    #expect(packed.isEmpty)
    #expect(sentMessages.isEmpty)
  }

  @Test("should keep a direct file's picked name and leave a direct file with none unnamed")
  func keepsDirectPickedName() async throws {
    // Given
    session()
    try await db.store(Self.message(Self.directID, .sending, ""))
    var unnamed = Self.uploadedItem()
    unnamed.id = "item-2"
    unnamed.itemIndex = 1
    unnamed.filename = nil
    unnamed.sniffedType = "application/pdf"
    try await attachments.insertAttachments([Self.uploadedItem(), unnamed])

    // When
    _ = try await repository.dispatchUploaded(Self.messageID)

    // Then
    let items = try packedItems()
    #expect(items.optJSONObject(0)?.optString("filename") == "report.pdf")
    #expect(items.optJSONObject(1)?["filename"] == nil)
  }

  // MARK: - groups

  @Test("should send the descriptor to every member, whatever features they have announced")
  func sendsDescriptorToEveryMember() async throws {
    // Given - nothing is known about Carol or Dave
    session(.push)
    try await uploadedMessage(Self.groupID)

    // When
    let sent = try await repository.dispatchUploaded(Self.messageID)

    // Then
    #expect(sent?.status == .sent)
    let byRecipient = byRecipient
    #expect(byRecipient[Self.carolDID]?.optString("type") == Self.attachmentType)
    #expect(byRecipient[Self.daveDID]?.optString("type") == Self.attachmentType)
    #expect(Set(packed.map(\.id)) == [Self.messageID])
    #expect(navia.inserts.isEmpty)
  }

  // MARK: - the stale sweep

  @Test("should leave a stale message with an item in transfer to the transfer layer")
  func leavesStaleInTransfer() async throws {
    // Given - a SENDING row long past the cutoff, its item still uploading
    try await db.store(Self.message(Self.directID, .sending, ""))
    var uploading = Self.uploadedItem()
    uploading.transferState = TransferState.uploading.rawValue
    uploading.uploadedAt = nil
    try await attachments.insertAttachments([uploading])

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: .max)

    // Then
    #expect(settled == 0)
    #expect(try await status() == MessageStatus.sending.rawValue)
  }

  @Test("should fail a stale message whose preparing item lost its source grant, with its items")
  func failsStaleLostGrant() async throws {
    // Given - a GET_CONTENT grant that went with the process that picked the file
    try await db.store(Self.message(Self.directID, .sending, ""))
    try await attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: "content://x/1")
    ])

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: .max)

    // Then
    #expect(settled == 1)
    #expect(try await status() == MessageStatus.failed.rawValue)
    #expect(
      try await attachments.getAttachment(Self.itemID)?.transferState
        == TransferState.failed.rawValue)
  }

  @Test("should keep a stale message whose preparing item still holds its grant")
  func keepsStaleWithGrant() async throws {
    // Given
    sources.grant("content://x/1")
    try await db.store(Self.message(Self.directID, .sending, ""))
    try await attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: "content://x/1")
    ])

    // When / Then
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 0)
    #expect(try await status() == MessageStatus.sending.rawValue)
  }

  @Test(
    "should keep a stale message whose item is encrypted again from this device's copy only while the copy is there"
  )
  func keepsStaleWhileCopyIsThere() async throws {
    // Given - a message sent again past its window, its item still to encrypt from the copy
    try await db.store(Self.message(Self.directID, .sending, ""))
    try await attachments.insertAttachments([
      testItem(
        Self.itemID, Self.messageID, .preparing, size: 30_000, paddedSize: Self.padded,
        sourceUri: "a.nyxb", blobKey: Self.key)
    ])
    let copy = try ciphertextFile(attachmentsDir, "a.nyxb", 10)

    // When / Then - the copy there is the transfer layer's own
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 0)
    #expect(try await status() == MessageStatus.sending.rawValue)

    // When / Then - the copy gone: failed, as a lost source is
    try FileManager.default.removeItem(at: copy)
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 1)
    #expect(try await status() == MessageStatus.failed.rawValue)
  }

  @Test("should settle a stale message whose items are all uploaded as a text, for the outbox")
  func settlesStaleUploaded() async throws {
    // Given - a process death between the last upload and the dispatch
    try await uploadedMessage(Self.directID)

    // When / Then
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 1)
    #expect(try await status() == MessageStatus.failed.rawValue)
    #expect(
      try await attachments.getAttachment(Self.itemID)?.transferState
        == TransferState.uploaded.rawValue)
  }
}

/// `RoomOutgoingAttachments` over the test tables with its transfer layer stubbed: the calls it
/// forwards to `TransferManager` answer as nyx-android's mocked `TransferManager` does here, and
/// are recorded; every other call goes to `inner`. `replayOf` answers `OutboxReplay.send`,
/// `resumeClaimed` the step the test sets, `resendAsNew` nil, `cancel` the answer the test sets,
/// and `failForLostSource` fails the message through the real `TransferStore`.
final class StubbedTransfers: OutgoingAttachments {
  /// One call to the transfer layer.
  enum Call: Hashable, Sendable {
    case replayOf(String)
    case resend(String)
    case resendAsNew(String)
    case cancel(String)
    case failForLostSource(String)
  }

  private struct State {
    var inner: RoomOutgoingAttachments?
    var calls: [Call] = []
    var inTurn: [Bool] = []
    var resendStep: ResendStep?
    var cancelAnswer = false
  }

  private let store: TransferStore
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(store: TransferStore) {
    self.store = store
  }

  /// The real rows' side every call but the transfer layer's goes to.
  var inner: RoomOutgoingAttachments? {
    get { state.withLockUnchecked { $0.inner } }
    set { state.withLockUnchecked { $0.inner = newValue } }
  }

  /// Every call to the transfer layer so far, in order.
  var calls: [Call] { state.withLockUnchecked { $0.calls } }

  /// Whether each `resumeClaimed` came as work that takes its turn (`SendsInTurn`).
  var inTurn: [Bool] { state.withLockUnchecked { $0.inTurn } }

  /// What `resumeClaimed` answers; a call before it is set fails the test.
  var resendStep: ResendStep? {
    get { state.withLockUnchecked { $0.resendStep } }
    set { state.withLockUnchecked { $0.resendStep = newValue } }
  }

  /// What `cancel` answers; false until the test sets it, as a mock's default.
  var cancelAnswer: Bool {
    get { state.withLockUnchecked { $0.cancelAnswer } }
    set { state.withLockUnchecked { $0.cancelAnswer = newValue } }
  }

  private func record(_ call: Call) {
    state.withLockUnchecked { $0.calls.append(call) }
  }

  private func room() throws -> RoomOutgoingAttachments {
    guard let inner else { throw TestFailure("no rows' side") }
    return inner
  }

  func hasItems(_ messageId: String) async throws -> Bool {
    try await room().hasItems(messageId)
  }

  func descriptorReplayable(_ messageId: String) async throws -> Bool {
    try await room().descriptorReplayable(messageId)
  }

  func replayOf(_ messageId: String) async throws -> OutboxReplay {
    record(.replayOf(messageId))
    return .send
  }

  func resumeClaimed(_ messageId: String) async throws -> ResendStep {
    record(.resend(messageId))
    state.withLockUnchecked { $0.inTurn.append(SendsInTurn.active) }
    guard let step = resendStep else { throw TestFailure("resend not stubbed") }
    return step
  }

  func resendAsNew(_ messageId: String) async throws -> String? {
    record(.resendAsNew(messageId))
    return nil
  }

  func cancel(_ messageId: String) async throws -> Bool {
    record(.cancel(messageId))
    return cancelAnswer
  }

  func deleteItemsOf(_ messageId: String) async throws -> [String] {
    try await room().deleteItemsOf(messageId)
  }

  func payloadOf(
    _ messageId: String, caption: String, recipientDids: [String],
    conversationType: ConversationType, timer: ChatTimer?, viewOnce: Bool
  ) async throws -> AttachmentPayload? {
    try await room().payloadOf(
      messageId, caption: caption, recipientDids: recipientDids,
      conversationType: conversationType, timer: timer, viewOnce: viewOnce)
  }

  func staleState(_ messageId: String) async throws -> StaleAttachments {
    try await room().staleState(messageId)
  }

  func failForLostSource(_ messageId: String) async throws -> Bool {
    record(.failForLostSource(messageId))
    return try await store.failMessage(messageId)
  }

  func localFilesOf(_ conversationId: String) async throws -> [String] {
    try await room().localFilesOf(conversationId)
  }

  func deleteLocalFiles(_ localFiles: [String]) async throws {
    try await room().deleteLocalFiles(localFiles)
  }

  func pickedSourcesOf(_ conversationId: String) async throws -> [String] {
    try await room().pickedSourcesOf(conversationId)
  }

  func releaseSources(_ sourceUris: [String]) {
    inner?.releaseSources(sourceUris)
  }
}
