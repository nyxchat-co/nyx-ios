import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import os

// The fakes and builders of nyx-android's `data/attachments/transfer` test support that the
// transfer tests and the data layer's attachment tests share: the picked sources, the transfer
// jobs' scheduler and export directory, the conversation, message and item rows and the
// ciphertext files the tests start from, and the export's share sheet and document picker.

/// The conversation of the test messages.
public let testConversationID = "conversation-1"

/// The blob id of the test items.
public let testBlobID = "0m2JeFP9JgrI1NtrYYWwSg"

/// The peer the test messages come from.
public let testPeerDID = "did:peer:2.Ez6LSpeer"

/// The picked items of a test, by source URI: nyx-android's `FakeAttachmentSources`. Each added
/// item has bytes, a description and a grant that a test can take away; opening one with no grant
/// throws `SourceGoneError`. `onOpen` can wrap or replace the source of every open.
public final class FakeAttachmentSources: AttachmentSources {
  public typealias OnOpen = @Sendable (String, any BlobByteSource) throws -> any BlobByteSource

  private struct State {
    var contents: [String: [UInt8]] = [:]
    var descriptions: [String: SourceDescription] = [:]
    var granted: Set<String> = []
    var kept: [String] = []
    var released: [String] = []
    var persistable = true
    var shownSizes: [String: ShownSize] = [:]
    var onOpen: OnOpen?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// The URIs whose grant `keepGrant` was asked for, in order.
  public var kept: [String] { state.withLock { $0.kept } }

  /// The URIs whose grant was given back, in order.
  public var released: [String] { state.withLock { $0.released } }

  /// Whether `keepGrant` keeps a grant; true until a test says otherwise.
  public var persistable: Bool {
    get { state.withLock { $0.persistable } }
    set { state.withLock { $0.persistable = newValue } }
  }

  public func add(
    _ uri: String, _ bytes: [UInt8], mediaType: String? = "application/pdf",
    name: String? = "report.pdf", reportSize: Bool = true
  ) {
    state.withLock {
      $0.contents[uri] = bytes
      $0.descriptions[uri] = SourceDescription(
        displayName: name, mediaType: mediaType, size: reportSize ? Int64(bytes.count) : nil)
      $0.granted.insert(uri)
    }
  }

  /// Sets what `shownSize` reports for `uri`; nothing for a URI not set.
  public func show(_ uri: String, as size: ShownSize) {
    state.withLock { $0.shownSizes[uri] = size }
  }

  public func shownSize(_ uri: String, kind: AttachmentKind) async -> ShownSize? {
    state.withLock { $0.shownSizes[uri] }
  }

  /// Sets what `describe` reports for `uri`.
  public func describe(_ uri: String, as description: SourceDescription) {
    state.withLock { $0.descriptions[uri] = description }
  }

  /// Gives this device a grant on `uri`, with nothing to read there: Android's
  /// `sources.granted += uri`.
  public func grant(_ uri: String) {
    state.withLock { _ = $0.granted.insert(uri) }
  }

  /// Takes away every grant, as the process that picked the items going does.
  public func revokeGrants() {
    state.withLock { $0.granted.removeAll() }
  }

  /// What every open does from now on with the source it would hand back.
  public func onOpen(_ onOpen: OnOpen?) {
    state.withLock { $0.onOpen = onOpen }
  }

  public func keepGrant(_ uri: String) -> Bool {
    state.withLock { state in
      state.kept.append(uri)
      return state.persistable
    }
  }

  public func releaseGrant(_ uri: String) {
    state.withLock { $0.released.append(uri) }
  }

  public func isGranted(_ uri: String) -> Bool { state.withLock { $0.granted.contains(uri) } }

  public func describe(_ uri: String) -> SourceDescription {
    state.withLock { $0.descriptions[uri] }
      ?? SourceDescription(displayName: nil, mediaType: nil, size: nil)
  }

  public func open(_ uri: String) throws -> any BlobByteSource {
    let (bytes, onOpen) = state.withLock { state in
      (state.granted.contains(uri) ? state.contents[uri] : nil, state.onOpen)
    }
    guard let bytes else { throw SourceGoneError() }
    let source = DataByteSource(Data(bytes))
    guard let onOpen else { return source }
    return try onOpen(uri, source)
  }
}

// MARK: - Transfer jobs

/// What the transfer layer asked the platform for: nyx-android's `FakeScheduler` of
/// `TransferManagerTest` and `CountingScheduler` of `MessageRepositoryImplAttachmentTest`. Every
/// request answers `result`.
public final class FakeTransferScheduler: TransferScheduler {
  /// One request for the preparation and the upload.
  public struct Scheduled: Hashable, Sendable {
    public let prepare: Bool
    public let upload: Bool
    public let bytes: Int64

    public init(prepare: Bool, upload: Bool, bytes: Int64) {
      self.prepare = prepare
      self.upload = upload
      self.bytes = bytes
    }
  }

  private struct State {
    var scheduled: [Scheduled] = []
    var downloadsScheduled: [Int64] = []
    var localScheduled = 0
    var cancelled = 0
    var result = ScheduleResult.scheduled
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var scheduled: [Scheduled] { state.withLock { $0.scheduled } }

  /// The estimate of each download job asked for, in order.
  public var downloadsScheduled: [Int64] { state.withLock { $0.downloadsScheduled } }

  /// How often the pass that keeps the note to self was asked for.
  public var localScheduled: Int { state.withLock { $0.localScheduled } }

  /// How often every job was cancelled.
  public var cancelled: Int { state.withLock { $0.cancelled } }

  public var result: ScheduleResult {
    get { state.withLock { $0.result } }
    set { state.withLock { $0.result = newValue } }
  }

  /// Forgets the download jobs asked for so far.
  public func clearDownloads() {
    state.withLock { $0.downloadsScheduled.removeAll() }
  }

  public func schedule(prepare: Bool, upload: Bool, estimatedUploadBytes: Int64)
    -> ScheduleResult
  {
    state.withLock { state in
      state.scheduled.append(
        Scheduled(prepare: prepare, upload: upload, bytes: estimatedUploadBytes))
      return state.result
    }
  }

  public func scheduleLocal() -> ScheduleResult {
    state.withLock { state in
      state.localScheduled += 1
      return state.result
    }
  }

  public func scheduleDownload(estimatedDownloadBytes: Int64) -> ScheduleResult {
    state.withLock { state in
      state.downloadsScheduled.append(estimatedDownloadBytes)
      return state.result
    }
  }

  public func cancelAll() {
    state.withLock { $0.cancelled += 1 }
  }
}

/// The export directory over `directory`: a sweep deletes everything there, as nyx-android's
/// `ExportDirectory` does, and each sweep and empty is counted.
public final class FakeExportDirectory: ExportDirectoryCleanup {
  public let directory: URL
  private let counts = OSAllocatedUnfairLock(initialState: (sweeps: 0, empties: 0))

  public init(directory: URL) {
    self.directory = directory
  }

  public var sweeps: Int { counts.withLock { $0.sweeps } }
  public var empties: Int { counts.withLock { $0.empties } }

  /// A copy of an item handed to another app, under `name`.
  @discardableResult
  public func exported(_ name: String = "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf") throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: name)
    try Data(repeating: 1, count: 100).write(to: file)
    return file
  }

  /// The names under the directory.
  public var names: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
      ?? []
  }

  public func sweep() {
    counts.withLock { $0.sweeps += 1 }
    for name in names { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
  }

  public func empty() async {
    counts.withLock { $0.empties += 1 }
    sweep()
  }
}

// MARK: - Rows and files

/// The row of an active conversation of `type` with no participants.
public func testConversation(_ id: String = testConversationID, type: ConversationType = .direct)
  -> ConversationRecord
{
  ConversationRecord(
    id: id, displayName: nil, participants: "[]", timestamp: 0, type: type.rawValue,
    status: ConversationStatus.active.rawValue)
}

/// The row of a file message this device sent, in `status`; a scheduled one has its time in
/// `scheduledAt`.
public func testMessage(
  _ id: String, status: MessageStatus = .sending, timestamp: Int64 = 1_000,
  conversationId: String = testConversationID, scheduledAt: Int64? = nil
) -> MessageRecord {
  MessageRecord(
    id: id, wireId: id, conversationId: conversationId, senderId: "did:peer:2.Ez6LSour",
    content: "", timestamp: timestamp, status: status.rawValue, type: MessageType.file.rawValue,
    scheduledAt: scheduledAt)
}

/// An item row of `messageId`: a `report.pdf` file in `state`, with what the test gives it.
public func testItem(
  _ id: String,
  _ messageId: String,
  _ state: TransferState,
  index: Int = 0,
  size: Int64 = 0,
  paddedSize: Int64 = 0,
  localFile: String? = nil,
  sourceUri: String? = nil,
  blobId: String? = nil,
  blobKey: Data? = nil,
  digest: Data? = nil,
  uploadUrl: String? = nil,
  transferredBytes: Int64 = 0,
  uploadedAt: Int64? = nil,
  conversationId: String = "conversation-1"
) -> AttachmentRecord {
  AttachmentRecord(
    id: id, messageId: messageId, conversationId: conversationId, messageTimestamp: 1_000,
    itemIndex: index, kind: "FILE", mediaType: "application/pdf",
    filename: "report.pdf", size: size, paddedSize: paddedSize, blobId: blobId, blobKey: blobKey,
    digest: digest, localFile: localFile, sourceUri: sourceUri, transferState: state.rawValue,
    transferredBytes: transferredBytes, uploadUrl: uploadUrl, uploadedAt: uploadedAt)
}

/// A ciphertext file of `length` bytes, as an `ENCRYPTED` item's file would be.
@discardableResult
public func ciphertextFile(_ directory: URL, _ name: String, _ length: Int64) throws -> URL {
  let file = directory.appending(path: name)
  try FileManager.default.createDirectory(
    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  let chunk = Data(repeating: 7, count: 64 * 1024)
  var left = length
  while left > 0 {
    let count = Int(min(left, Int64(chunk.count)))
    try handle.write(contentsOf: chunk.prefix(count))
    left -= Int64(count)
  }
  return file
}

// MARK: - Export presenters

/// A share sheet that records what it was asked to show and is gone at once: what the export tests
/// and the composition root's export launcher tests share.
@MainActor
public final class FakeShareSheet: ShareSheetPresenting {
  public private(set) var requests: [ShareSheetRequest] = []

  public init() {}

  public func present(_ request: ShareSheetRequest) async {
    requests.append(request)
  }
}

/// A document picker that records the file it was asked to export, with its bytes then, and
/// answers `picked`.
@MainActor
public final class FakeDocumentExportPicker: DocumentExportPresenting {
  public var picked = true
  public private(set) var exported: [(file: URL, bytes: Data?)] = []

  public init() {}

  public func presentExport(of file: URL) async -> Bool {
    exported.append((file, try? Data(contentsOf: file)))
    return picked
  }
}

// MARK: - Microphone

/// A microphone grant the test sets: `granted` until a request, which answers `answer` (`granted`
/// unless given) and grants from then on when that is true. It counts the requests.
public final class FakeMicrophoneAccess: MicrophoneAccess {
  private let state: OSAllocatedUnfairLock<(granted: Bool, answer: Bool, requests: Int)>

  public init(granted: Bool, answer: Bool? = nil) {
    state = OSAllocatedUnfairLock(initialState: (granted, answer ?? granted, 0))
  }

  public var isGranted: Bool { state.withLock { $0.granted } }

  /// How many times the grant was asked for.
  public var requests: Int { state.withLock { $0.requests } }

  public func request() async -> Bool {
    state.withLock { state in
      state.requests += 1
      if state.answer { state.granted = true }
      return state.answer
    }
  }
}

/// A `MediaQualityRepository` held in memory: nyx-android's `FixedMediaQuality`. `current` is what
/// Settings says, `reads` counts the times it was asked, and `failure` makes every read throw, as
/// the encrypted preferences do when they cannot be read.
public final class FixedMediaQuality: MediaQualityRepository {
  public struct Unreadable: Error {}

  private struct State {
    var current: MediaQuality
    var reads = 0
    var unreadable = false
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(_ current: MediaQuality = .standard) {
    state = OSAllocatedUnfairLock(initialState: State(current: current))
  }

  public var current: MediaQuality {
    get { state.withLock { $0.current } }
    set { state.withLock { $0.current = newValue } }
  }

  /// How many times the level was read.
  public var reads: Int { state.withLock { $0.reads } }

  /// Whether every read throws.
  public var unreadable: Bool {
    get { state.withLock { $0.unreadable } }
    set { state.withLock { $0.unreadable = newValue } }
  }

  public func quality() throws -> MediaQuality {
    try state.withLock { state in
      state.reads += 1
      if state.unreadable { throw Unreadable() }
      return state.current
    }
  }

  public func setQuality(_ quality: MediaQuality) throws {
    state.withLock { $0.current = quality }
  }
}

/// A system video player that records each request it was asked to show, with the copy it showed.
@MainActor
public final class FakeVideoPlayer: VideoPlayerPresenting {
  public private(set) var requests: [VideoPlayerRequest] = []
  public private(set) var played: [URL?] = []
  public private(set) var closedForLock = 0
  /// What happens while the player is up, after the request is recorded: the user watching.
  public var whileUp: (@MainActor () -> Void)?

  public init() {}

  public func present(_ request: VideoPlayerRequest) async {
    requests.append(request)
    played.append(request.url)
    whileUp?()
  }

  public func closeForLock() { closedForLock += 1 }
}

/// The whistle lanes of a test: one lane for every whistle thread, or none, each ask recorded, and
/// every `clear()` counted.
public final class FakeWhistleBlobLanes: WhistleBlobLanes {
  private struct State {
    public var lane: BlobLane?
    public var asked: [String] = []
    var cleared = 0
    var mailboxes: [String: any BlobGrants] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// The control requests of each mailbox, by its DID.
  public var mailboxes: [String: any BlobGrants] {
    get { state.withLock { $0.mailboxes } }
    set { state.withLock { $0.mailboxes = newValue } }
  }

  public func grantsOf(mailboxDid: String) -> (any BlobGrants)? {
    state.withLock { $0.mailboxes[mailboxDid] }
  }

  /// The lane of every whistle thread; nil for a thread whose account cannot be named.
  public var lane: BlobLane? {
    get { state.withLock { $0.lane } }
    set { state.withLock { $0.lane = newValue } }
  }

  public var asked: [String] { state.withLock { $0.asked } }
  public var cleared: Int { state.withLock { $0.cleared } }

  public func laneOf(conversationId: String) async -> BlobLane? {
    state.withLock {
      $0.asked.append(conversationId)
      return $0.lane
    }
  }

  public func clear() {
    state.withLock { $0.cleared += 1 }
  }
}

/// Uploads and downloads of a lane whose test never moves a byte: every call fails the test.
public struct UnusedBlobTransfers: BlobUploads, BlobDownloads {
  public init() {}

  public func put(
    target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64
  )
    async throws -> BlobPutResult
  {
    throw UnusedBlobTransfersError()
  }

  public func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    throw UnusedBlobTransfersError()
  }

  public func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64, sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    throw UnusedBlobTransfersError()
  }
}

struct UnusedBlobTransfersError: Error {}

/// A whistle control that records each request and answers from a queue.
public final class FakeWhistleControl: WhistleControl {
  public struct Asked: Sendable {
    public let whistleDid: String
    public let type: String
    public let requires: Set<MediatorFeature>
    public let members: JSONObject
  }

  private struct State {
    var asked: [Asked] = []
    var answers: [ControlReply] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var asked: [Asked] { state.withLock { $0.asked } }

  public func answer(_ reply: ControlReply) { state.withLock { $0.answers.append(reply) } }

  public func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    state.withLock { state in
      state.asked.append(
        Asked(whistleDid: whistleDid, type: type, requires: requires, members: members))
      return state.answers.removeFirst()
    }
  }

  public func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}
