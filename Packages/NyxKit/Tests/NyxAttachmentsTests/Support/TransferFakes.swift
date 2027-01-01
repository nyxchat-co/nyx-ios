import CryptoKit
import Foundation
import NyxBlobCrypto
import NyxData
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

// The fakes and builders of the transfer tests: nyx-android's `TransferFakes.kt`. The grants
// extend the fakes of `BlobFakes.swift`; the sources, the session check, the scheduler, the export
// directory, the conversation, message and item rows, `ciphertextFile` and the test ids are the
// shared ones of NyxTestSupport (`AttachmentTransferFakes.swift`), which the data layer's
// attachment tests take too; the preferences are the shared `InMemoryAutoDownloadPreferences`, and
// Android's `NoOutgoingAttachments` is the shared `FakeOutgoingAttachments` unstubbed.

/// The relay target of a grant: a handle and a token of the shape the mediator hands out.
let testRelayTarget = BlobTarget.relay(handle: "AAAAAAAAAAAAAAAAAAAAAA", token: "token")

/// The automatic downloads' policy over `preferences`, with the counts' day by `clock`, in
/// milliseconds since 1970.
func testAutoDownloadPolicy(
  preferences: InMemoryAutoDownloadPreferences = InMemoryAutoDownloadPreferences(),
  clock: @escaping @Sendable () -> Int64
) -> AutoDownloadPolicy {
  AutoDownloadPolicy(
    settings: AutoDownloadSettingsRepositoryImpl(preferences: preferences),
    counts: AutoDownloadCounts(
      preferences: preferences, clock: clock,
      random: { Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }) }))
}

/// An encrypted database in a folder of the test's own, with the stores the transfers read:
/// Android's in-memory `TestAppDatabase` and its `transactionRunner()`.
final class TransferTestDatabase: Sendable {
  let folder = TemporaryFolder()
  let database: NyxDatabase
  let attachments: AttachmentStore
  let messages: MessageStore
  let conversations: ConversationStore
  let transaction: GRDBTransactionRunner

  init() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(
        passphrase: (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }),
      directory: folder.url.appending(path: "db", directoryHint: .isDirectory))
    attachments = AttachmentStore(database: database)
    messages = MessageStore(database: database)
    conversations = ConversationStore(database: database)
    transaction = GRDBTransactionRunner(database: database)
  }

  deinit {
    try? database.close()
  }

  func transferStore(atMaximum: @escaping @Sendable () -> Bool = { false }) -> TransferStore {
    TransferStore(
      attachmentStore: attachments, messageStore: messages,
      mailboxStore: MailboxStore(database: database),
      deviceStore: DeviceStore(database: database), transaction: transaction,
      atMaximum: { atMaximum() })
  }

  /// Stores the chat of the tests with its two participants, ours under the DID the main device
  /// has there.
  func insertChatWithParticipants() async throws {
    var chat = testConversation()
    chat.participants = ConversationMapper.serializeParticipants(
      [("did:peer:2.Ez6LSour", true), (testPeerDID, false)].map { did, ours in
        Participant(
          userId: did, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: ours)
      })
    try await conversations.insertConversation(chat)
  }

  /// Makes this a linked device, with no DID of its own in any chat yet.
  func linkDevice() async throws {
    try await DeviceStore(database: database).putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "ours",
        linkPeerDid: "peer"))
  }

  /// Makes this a linked device whose chat `conversationId` is on a mailbox of its own.
  func linkOnMailbox(_ conversationId: String) async throws {
    try await linkDevice()
    let mailboxes = MailboxStore(database: database)
    try await mailboxes.insert(
      MailboxRecord(did: "did:peer:2.EzSeat", wakeKey: Data(repeating: 1, count: 32)))
    try await mailboxes.bind(did: "did:peer:2.EzSeat", conversation: conversationId)
  }

  func downloadStore(atMaximum: @escaping @Sendable () -> Bool = { false }) -> DownloadStore {
    let store = transferStore(atMaximum: atMaximum)
    return DownloadStore(
      attachmentStore: attachments, messageStore: messages, conversationStore: conversations,
      mailboxStore: MailboxStore(database: database), transaction: transaction,
      waitsForOwnDid: { try await store.waitsForOwnDid(conversation: $0) })
  }

  /// The row of `id`; fails the test when there is none.
  func stored(_ id: String) async throws -> AttachmentRecord {
    guard let row = try await attachments.getAttachment(id) else {
      throw TestFailure("no row \(id)")
    }
    return row
  }
}

/// A message a peer sent us, as the receive path stores it.
func testReceivedMessage(
  _ id: String, conversationId: String = testConversationID, senderId: String = testPeerDID,
  timestamp: Int64 = 1_000
) -> MessageRecord {
  MessageRecord(
    id: id, wireId: id, conversationId: conversationId, senderId: senderId, content: "",
    timestamp: timestamp, status: MessageStatus.delivered.rawValue,
    type: MessageType.file.rawValue)
}

/// A `nyx-blob-1` object sealed by the real cipher, with what its descriptor says about it.
struct SealedObject: Sendable {
  let bytes: [UInt8]
  let key: Data
  let size: Int64
  let paddedSize: Int64
  let digest: Data

  var ciphertextSize: Int64 { Int64(bytes.count) }
}

func sealObject(
  _ content: [UInt8], key: Data = Data(repeating: 9, count: 32), paddedSize: Int64? = nil
)
  throws -> SealedObject
{
  let output = DataByteSink()
  let padded = try paddedSize ?? BlobBuckets.pad(Int64(content.count))
  let sealed = try BlobCipher().encrypt(
    content: DataByteSource(Data(content)), output: output, key: key, size: Int64(content.count),
    paddedSize: padded)
  return SealedObject(
    bytes: [UInt8](output.data), key: key, size: Int64(content.count),
    paddedSize: sealed.paddedSize, digest: sealed.digest)
}

/// A received item of `sealed`'s object, in `state`.
func testReceivedItem(
  _ id: String,
  _ messageId: String,
  _ state: TransferState,
  _ sealed: SealedObject,
  index: Int = 0,
  kind: String = "FILE",
  blobId: String = testBlobID,
  localFile: String? = nil,
  size: Int64? = nil,
  digest: Data? = nil,
  key: Data? = nil,
  conversationId: String = "conversation-1"
) -> AttachmentRecord {
  AttachmentRecord(
    id: id, messageId: messageId, conversationId: conversationId, messageTimestamp: 1_000,
    itemIndex: index, kind: kind,
    mediaType: kind == "IMAGE" ? "image/jpeg" : "application/pdf", size: size ?? sealed.size,
    paddedSize: sealed.paddedSize, blobId: blobId, blobKey: key ?? sealed.key,
    digest: digest ?? sealed.digest, localFile: localFile, transferState: state.rawValue)
}

/// A file store under `directory`, whose sweep finds no row naming anything: Android's
/// `AttachmentFileStore({ emptyList() }, …, { noBackupDir })`.
func testFileStore(_ directory: URL) -> AttachmentFileStore {
  AttachmentFileStore(referencedFileNames: { [] }, directory: directory)
}

/// `count` bytes from a generator seeded with `seed`: what Kotlin's `Random(seed).nextBytes`
/// stands for, the same bytes on every run though not Kotlin's.
func seededBytes(_ count: Int, seed: UInt64) -> [UInt8] {
  var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
  return (0..<count).map { _ in
    // xorshift64*
    state ^= state >> 12
    state ^= state << 25
    state ^= state >> 27
    return UInt8(truncatingIfNeeded: (state &* 0x2545_F491_4F6C_DD1D) >> 56)
  }
}

/// Counts the reads that reach `source`, and runs `onRead` with the count after each one:
/// Android's `CountingInputStream`.
final class CountingReads: BlobByteSource {
  private let source: any BlobByteSource
  private let onRead: (Int) throws -> Void
  private let count = OSAllocatedUnfairLock(initialState: 0)

  init(_ source: any BlobByteSource, onRead: @escaping (Int) throws -> Void = { _ in }) {
    self.source = source
    self.onRead = onRead
  }

  var reads: Int { count.withLock { $0 } }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let read = try source.read(into: buffer)
    try onRead(
      count.withLock { count in
        count += 1
        return count
      })
    return read
  }
}

// MARK: - Downloads and uploads

/// GETs answered from a queue, each answer writing into the sink the way `BlobHttpClient` does: a
/// sink that throws ends the call as `BlobHttpFailure.localIo`. Each call's offset is recorded. An
/// answer may wait, and throw when its task is cancelled, as a GET in flight does.
final class FakeBlobDownloads: BlobDownloads {
  typealias Answer =
    @Sendable (_ offset: Int64, _ sink: any BlobByteSink) async throws ->
    BlobGetResult

  /// What the real client copies per read.
  private static let piece = 64 * 1024

  private struct State {
    var answers: [Answer] = []
    var offsets: [Int64] = []
    var onGet: @Sendable () async throws -> Void = {}
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var offsets: [Int64] { state.withLock { $0.offsets } }

  /// The answers not taken yet.
  var answersLeft: Int { state.withLock { $0.answers.count } }

  /// Called inside each GET, before it answers: lets a test hold a download in flight.
  func onGet(_ onGet: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.onGet = onGet }
  }

  func answer(_ answer: @escaping Answer) {
    state.withLock { $0.answers.append(answer) }
  }

  /// Answers the next GET with `objectBytes` from its offset, at most `limit` bytes of it.
  func serve(_ objectBytes: [UInt8], limit: Int = .max) {
    answer { offset, sink in
      let start = Int(offset)
      let end = limit >= objectBytes.count - start ? objectBytes.count : start + limit
      return Self.write(sink, Array(objectBytes[start..<end]))
    }
  }

  /// Answers the next GET with exactly `bytes`, whatever its offset.
  func serveBytes(_ bytes: [UInt8]) {
    answer { _, sink in Self.write(sink, bytes) }
  }

  /// Answers the next GET with `bytes` written, then a failure, as a connection cut mid-body.
  func serveThenFail(_ bytes: [UInt8], _ failure: BlobHttpFailure) {
    answer { _, sink in
      switch Self.write(sink, bytes) {
      case .received: .failed(failure)
      case .failed(let written): .failed(written)
      }
    }
  }

  func fail(_ failure: BlobHttpFailure) {
    answer { _, _ in .failed(failure) }
  }

  func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64,
    sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    let onGet = state.withLock { state in
      state.offsets.append(offset)
      return state.onGet
    }
    try await onGet()
    let answer = state.withLock { $0.answers.isEmpty ? nil : $0.answers.removeFirst() }
    guard let answer else { throw TestFailure("no GET answer queued") }
    return try await answer(offset, sink)
  }

  /// Writes `bytes` into `sink` in the client's pieces: `.received`, or `.failed(.localIo)` once
  /// the sink throws.
  static func write(_ sink: any BlobByteSink, _ bytes: [UInt8]) -> BlobGetResult {
    var written = 0
    while written < bytes.count {
      let length = min(piece, bytes.count - written)
      do {
        try bytes.withUnsafeBytes {
          try sink.write(UnsafeRawBufferPointer(rebasing: $0[written..<(written + length)]))
        }
      } catch {
        return .failed(.localIo)
      }
      written += length
    }
    return .received(bytes: Int64(written))
  }
}

/// PUTs and status queries answered from queues; each call is recorded as (offset, length), a
/// query as (-1, 0).
final class FakeBlobUploads: BlobUploads {
  struct Call: Hashable, Sendable {
    let offset: Int64
    let length: Int64

    init(_ offset: Int64, _ length: Int64) {
      self.offset = offset
      self.length = length
    }
  }

  private struct State {
    var putAnswers: [BlobPutResult] = []
    var queryAnswers: [BlobPutResult] = []
    var calls: [Call] = []
    var onPut: @Sendable () async throws -> Void = {}
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var calls: [Call] { state.withLock { $0.calls } }

  func answerPut(_ answer: BlobPutResult) {
    state.withLock { $0.putAnswers.append(answer) }
  }

  func answerQuery(_ answer: BlobPutResult) {
    state.withLock { $0.queryAnswers.append(answer) }
  }

  /// Called inside each PUT, before it answers: lets a test hold an upload in flight.
  func onPut(_ onPut: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.onPut = onPut }
  }

  func put(target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64)
    async throws -> BlobPutResult
  {
    let onPut = state.withLock { state in
      state.calls.append(Call(offset, length))
      return state.onPut
    }
    try await onPut()
    let answer = state.withLock { $0.putAnswers.isEmpty ? nil : $0.putAnswers.removeFirst() }
    guard let answer else { throw TestFailure("no PUT answer queued") }
    return answer
  }

  func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    let answer = state.withLock { state in
      state.calls.append(Call(-1, 0))
      return state.queryAnswers.isEmpty ? nil : state.queryAnswers.removeFirst()
    }
    guard let answer else { throw TestFailure("no status answer queued") }
    return answer
  }
}

// MARK: - Download conditions

/// `DownloadConditions` the test sets: the foreground and the network as state cells.
final class FakeDownloadConditions: DownloadConditions {
  private let foregroundCell: StateCell<Bool>
  private let networkCell: StateCell<DownloadNetwork>

  init(foreground: Bool = true, network: DownloadNetwork = .unmetered) {
    foregroundCell = StateCell(foreground)
    networkCell = StateCell(network)
  }

  var foreground: Bool {
    get { foregroundCell.value }
    set { foregroundCell.value = newValue }
  }

  func observeForeground() -> AsyncStream<Bool> { foregroundCell.observe() }

  var network: DownloadNetwork {
    get { networkCell.value }
    set { networkCell.value = newValue }
  }

  func observeNetwork() -> AsyncStream<DownloadNetwork> { networkCell.observe() }
}

// MARK: - Preparing

/// Every file under `directory`, by its path there, sorted: Android's `filesOnDisk()`.
func filesOnDisk(_ directory: URL) -> [String] {
  let root = directory.path(percentEncoded: false)
  guard let paths = FileManager.default.enumerator(atPath: root) else { return [] }
  var files: [String] = []
  for case let path as String in paths {
    var isDirectory: ObjCBool = false
    let full = (root as NSString).appendingPathComponent(path)
    if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory),
      !isDirectory.boolValue
    {
      files.append(path)
    }
  }
  return files.sorted()
}

/// The plaintext of `item`'s object, its file under `directory`'s `attachments/`, decrypted under
/// what its row says.
func decryptedItem(_ item: AttachmentRecord, in directory: URL) throws -> [UInt8] {
  let name = try #require(item.localFile)
  let file = directory.appending(path: "attachments/\(name)")
  let output = DataByteSink()
  try BlobCipher().decrypt(
    input: DataByteSource(try Data(contentsOf: file)), output: output,
    key: try #require(item.blobKey), size: item.size, paddedSize: item.paddedSize,
    digest: try #require(item.digest))
  return [UInt8](output.data)
}

/// The SHA-256 of `file`'s bytes: what the row's digest of its object must be.
func sha256(of file: URL) throws -> Data {
  Data(SHA256.hash(data: try Data(contentsOf: file)))
}

/// Runs `body` to its end from synchronous code, such as a source's read: Kotlin's
/// `runBlocking`. `body` runs in a task of its own while the calling thread waits.
func runBlocking<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
  let result = OSAllocatedUnfairLock<Result<T, any Error>?>(initialState: nil)
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    let outcome: Result<T, any Error>
    do {
      outcome = .success(try await body())
    } catch {
      outcome = .failure(error)
    }
    result.withLock { $0 = outcome }
    done.signal()
  }
  done.wait()
  // The task stores its outcome before it signals
  guard let outcome = result.withLock({ $0 }) else { preconditionFailure("no outcome") }
  return try outcome.get()
}

/// A task a callback cancels, perhaps before the test has stored it: a cancel that comes first is
/// passed on once it is. Android's `lateinit var preparation: Deferred<…>`.
final class CancelBox: Sendable {
  private struct State {
    var task: (any CancellableTask)?
    var cancelled = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func hold(_ task: some CancellableTask) {
    let cancelNow = state.withLock { state in
      state.task = task
      return state.cancelled
    }
    if cancelNow { task.cancel() }
  }

  func cancel() {
    let task = state.withLock { state in
      state.cancelled = true
      return state.task
    }
    task?.cancel()
  }
}

/// What `CancelBox` holds: a task of any result.
protocol CancellableTask: Sendable {
  func cancel()
}

extension Task: CancellableTask {}

/// The last of the sources a test wrapped, for it to count the reads of: Android's
/// `lateinit var counted: CountingInputStream`.
final class LastCounted: Sendable {
  private let source = OSAllocatedUnfairLock<CountingReads?>(uncheckedState: nil)

  /// Wraps `wrapped` in a `CountingReads` running `onRead`, and keeps it as the last.
  func wrap(_ wrapped: any BlobByteSource, onRead: @escaping (Int) throws -> Void)
    -> any BlobByteSource
  {
    let counted = CountingReads(wrapped, onRead: onRead)
    source.withLockUnchecked { $0 = counted }
    return counted
  }

  /// The reads of the last source wrapped, or -1 when none was.
  var reads: Int { source.withLockUnchecked { $0?.reads ?? -1 } }
}
