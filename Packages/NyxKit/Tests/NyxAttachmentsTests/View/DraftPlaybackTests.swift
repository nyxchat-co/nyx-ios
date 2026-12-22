import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// A voice note still in the composer plays from the file it was encrypted into
/// (`docs/protocols/attachments.md`, "On the device"): the player's data source reaches the draft
/// through `AttachmentViewStore` by its playback id, decrypting with the key the draft keeps in
/// memory, and the id stops resolving the moment the draft is sent, discarded or locked away.
/// Nothing is copied: no plaintext is written anywhere to make it playable. nyx-android's
/// `DraftPlaybackTest`.
///
/// One case differs: Android zeroes the row's key copy once the data source has opened it, which
/// a `Data` value cannot do in place, so the case here holds that every open gets a copy of its
/// own and the draft's key stays whole (`docs/parity.md`).
@Suite("DraftPlayback", .timeLimit(.minutes(1)))
struct DraftPlaybackTests {
  private let folder = TemporaryFolder("NyxDraftPlaybackTests")
  private let session = FakeSessionUsable()
  private let files: TestMediaFiles
  private let drafts: VoiceDrafts
  private let store: AttachmentViewStore

  init() throws {
    let noBackup = folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    let files = TestMediaFiles(noBackup: noBackup)
    let drafts = VoiceDrafts(files: files, sessionOpen: { true })
    let fileStore = testFileStore(noBackup)
    self.files = files
    self.drafts = drafts
    store = AttachmentViewStore(
      readItem: { _ in nil }, readThumbnail: { _ in nil }, readLinkPreviewThumb: { _ in nil },
      fileStore: { fileStore },
      session: session, readDraft: { drafts.playbackItem($0) })
  }

  @Test("should read the draft's note back through the data source, decrypted, by its playback id")
  func readsBackByPlaybackId() async throws {
    let plaintext = TestMp4.file(mdat: (0..<150_000).map { UInt8($0 % 251) })
    let draft = try await draft(plaintext)

    let read = try await readAll(draft.playbackId)

    #expect(read == plaintext)
    // The only file under the store is the ciphertext the draft was made with
    #expect(TestMediaFiles.names(files.attachments) == [draft.localFile])
    #expect(TestMediaFiles.names(files.tmp).isEmpty)
  }

  @Test("should hand each open a copy of the key of its own and leave the draft's whole")
  func keyCopyPerOpen() async throws {
    let plaintext = TestMp4.file()
    let draft = try await draft(plaintext)
    let first = try #require(drafts.playbackItem(draft.playbackId))
    let second = try #require(drafts.playbackItem(draft.playbackId))

    #expect(first.blobKey == second.blobKey)
    #expect(first.blobKey?.count == NyxBlob.keySize)

    // The draft still opens again after an open and a close
    #expect(try await readAll(draft.playbackId) == plaintext)
    #expect(try await readAll(draft.playbackId) == plaintext)
  }

  @Test("should give the player a row that names the draft and no message")
  func rowNamesTheDraft() async throws {
    let draft = try await draft(TestMp4.file())

    let row = try #require(try await store.item(draft.playbackId))

    #expect(row.id == draft.playbackId)
    #expect(row.kind == AttachmentKind.voice.rawValue)
    #expect(row.mediaType == "audio/mp4")
    #expect(row.durationMs == 7_400)
    #expect(row.messageId == "")
    // The id does not carry the file name
    #expect(!row.id.contains(draft.localFile))
    #expect(try await store.item("some-other-item") == nil)
  }

  @Test("should stop resolving once the draft is discarded or the app locks")
  func stopsOnDiscardOrLock() async throws {
    let discarded = try await draft(TestMp4.file())
    let locked = try await draft(TestMp4.file())

    discarded.discard()
    #expect(try await store.item(discarded.playbackId) == nil)

    drafts.discardAll()
    #expect(try await store.item(locked.playbackId) == nil)
  }

  @Test("should stop resolving once the draft is sent")
  func stopsOnceSent() async throws {
    let draft = try await draft(TestMp4.file())

    _ = draft.take()
    // Still playing while its rows are stored
    #expect(try await store.item(draft.playbackId) != nil)
    try draft.sent()

    #expect(try await store.item(draft.playbackId) == nil)
  }

  @Test("should refuse a read once the session is not usable")
  func refusesWhenSessionClosed() async throws {
    let draft = try await draft(TestMp4.file())
    session.usable = false

    do {
      _ = try await store.item(draft.playbackId)
      Issue.record("a locked session opens nothing")
    } catch let error as AttachmentViewError {
      #expect(error.reason == .sessionClosed)
    }
  }

  @Test("should not resolve an id that is not a draft's, whatever follows the prefix")
  func unknownDraftId() {
    #expect(drafts.playbackItem("draft-\(UUID().uuidString)") == nil)
    #expect(drafts.playbackItem("not-a-draft") == nil)
  }

  private func draft(_ plaintext: [UInt8]) async throws -> VoiceDraft {
    let file = try files.newTmpFile()
    try Data(plaintext).write(to: file)
    let recording = VoiceRecording(file: file, durationMs: 7_400, waveform: [3, 90, 120])
    let result = try await drafts.finalise(recording)
    guard case .ready(let draft) = result else {
      throw TestFailure("\(result)")
    }
    return draft
  }

  private func readAll(_ playbackId: String) async throws -> [UInt8] {
    let source = BlobDataSource(
      attachmentId: playbackId, store: store, cipher: BlobCipher(),
      clock: { 0 }, sleep: { _ in })
    defer { source.close() }
    _ = try await source.open(BlobDataSpec(url: BlobDataSource.uriFor(playbackId)))
    var out: [UInt8] = []
    while let bytes = try await source.read(7_001) { out += bytes }
    return out
  }
}
