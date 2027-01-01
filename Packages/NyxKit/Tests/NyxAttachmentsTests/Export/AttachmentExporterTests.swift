import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxL10n
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AttachmentExporter` (`docs/protocols/attachments.md`, "On the device"): "Open with" and "Share"
/// decrypt an item, through the real cipher and under the session check, into a randomly named copy
/// in `tmp/exports/` and hand out its URL with the claimed type and the sanitised name; "Save to
/// device" streams the same plaintext into the user's document, with no copy at all, and the
/// options name and type that document by what the bytes are, from the sniffed type the row holds
/// or from the bytes when it holds none. What the policy does not offer, a locked session and a
/// lock in the middle leave nothing behind. The port of nyx-android's `AttachmentExporterTest`,
/// case for case.
@Suite("AttachmentExporter", .timeLimit(.minutes(1)))
final class AttachmentExporterTests: Sendable {
  private static let item = "item-1"
  private static let pdf = "application/pdf"
  private static let octet = "application/octet-stream"
  private static let all: Set<ExportAction> = [.save, .openWith, .share]
  private static let document = URL(filePath: "/var/mobile/Documents/42/report.pdf")

  /// A document the user created, as a save opens it: what was written, and whether it was closed.
  final class RecordingOutput: ExportOutput, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (bytes: [UInt8](), closed: false))

    var bytes: [UInt8] { state.withLock { $0.bytes } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func write<T: DataProtocol>(contentsOf data: T) throws {
      let bytes = [UInt8](data)
      state.withLock { $0.bytes += bytes }
    }

    func close() throws { state.withLock { $0.closed = true } }
  }

  /// The session check of the exporter's store: true, then false once `lockAfterChecks` passed.
  final class CountingSession: SessionUsableCheck {
    private let fake: FakeViewStore
    private let state = OSAllocatedUnfairLock(initialState: (checks: 0, lockAfter: Int.max))

    init(_ fake: FakeViewStore) {
      self.fake = fake
    }

    func lock(afterChecks count: Int) { state.withLock { $0.lockAfter = count } }

    func checkSessionUsable() -> Bool {
      fake.usable
        && state.withLock { state in
          state.checks += 1
          return state.checks <= state.lockAfter
        }
    }
  }

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore
  private let session: CountingSession
  private let store: AttachmentViewStore
  private let clock = TestClock()
  private let conversations = OSAllocatedUnfairLock(initialState: [String: ExportMessage]())
  private let documents = OSAllocatedUnfairLock(initialState: [URL: RecordingOutput]())
  private let discarded = OSAllocatedUnfairLock(initialState: [URL]())

  private var tmp: URL { folder.url.appending(path: "tmp", directoryHint: .isDirectory) }
  private var exportDir: URL { tmp.appending(path: "exports", directoryHint: .isDirectory) }

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
    session = CountingSession(fake)
    let fake = fake
    let files = fake.files
    store = AttachmentViewStore(
      readItem: { fake.row($0) }, readThumbnail: { _ in nil }, readLinkPreviewThumb: { _ in nil },
      fileStore: { files }, session: session)
  }

  /// The directory the exporter writes into; file times are on the real wall clock, as the files'.
  private func directory() -> ExportDirectory {
    let clock = clock
    return ExportDirectory(
      directory: exportDir, clock: clock, wallNow: { Date() },
      elapsedRealtime: { clock.now.offset })
  }

  private func exporter(_ directory: ExportDirectory) -> AttachmentExporter {
    let conversations = conversations
    let documents = documents
    let discarded = discarded
    return AttachmentExporter(
      store: store, messageOf: { messageId in conversations.withLock { $0[messageId] } },
      directory: directory, openDocument: { url in documents.withLock { $0[url] } },
      discardDocument: { url in discarded.withLock { $0.append(url) } })
  }

  /// Stores `id` as a received item of a `conversation` conversation.
  private func received(
    _ id: String,
    _ content: [UInt8],
    kind: AttachmentKind = .file,
    mediaType: String = AttachmentExporterTests.pdf,
    filename: String? = "Quarterly report.pdf",
    conversation: ConversationType = .direct,
    state: TransferState = .available,
    viewOnce: Bool = false
  ) throws {
    try fake.putItem(
      id, content, state: state, kind: kind, mediaType: mediaType, filename: filename)
    conversations.withLock {
      $0["message-\(id)"] = ExportMessage(conversation: conversation, viewOnce: viewOnce)
    }
  }

  private func list(_ url: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func deleteFile(_ id: String) throws {
    try FileManager.default.removeItem(at: try fake.files.fileFor(fake.fileName(id)))
  }

  private func failure(_ block: () async throws -> Void) async -> AttachmentViewError.Reason? {
    do {
      try await block()
      return nil
    } catch {
      return (error as? AttachmentViewError)?.reason
    }
  }

  private func isRandomFolder(_ name: String) -> Bool {
    let pattern = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
    guard let regex = try? Regex(pattern) else { return false }
    return name.wholeMatch(of: regex) != nil
  }

  @Test(
    "should name a shared copy without a file name by its kind and the share time, locale formatted, never by an id"
  )
  func namesUnnamedCopyByKindAndTime() throws {
    // Given - a photo without a name, shared on 2026-12-16 at 19:58
    let unnamed = AttachmentRecord(
      id: "a", messageId: "m", conversationId: "c", messageTimestamp: 0, itemIndex: 0,
      kind: "image", mediaType: "image/jpeg", size: 1, paddedSize: 1, transferState: "available")
    let when = Calendar(identifier: .gregorian).date(
      from: DateComponents(
        timeZone: .current, year: 2026, month: 12, day: 16, hour: 19, minute: 58))!

    // When
    let name = AttachmentExporter.shareName(
      unnamed, kind: .image, now: when, locale: Locale(identifier: "sv_SE"))

    // Then
    #expect(name == "\(L10n.string(.attachmentShareNamePhoto)) 2026-12-16 19.58.jpg")
  }

  // MARK: - Open with and share

  @Test(
    "should decrypt a PDF into a randomly named copy in export and hand out its URI, claimed type and sanitised name"
  )
  func decryptsPdf() async throws {
    // Given - three chunks of content
    let content = pdfContent(150_000)
    try received(Self.item, content, filename: "Quarterly\u{202E}report.pdf")
    let exporter = exporter(directory())

    // When
    let exported = try #require(try await exporter.export(Self.item, action: .openWith))

    // Then - one copy, under its readable name in a folder named at random, holding the plaintext
    let folders = list(exportDir)
    try #require(folders.count == 1)
    #expect(isRandomFolder(folders[0]), "\(folders[0])")
    let copy = exportDir.appending(path: folders[0]).appending(path: "Quarterlyreport.pdf")
    #expect([UInt8](try Data(contentsOf: copy)) == content)
    #expect(exported.url.lastPathComponent == "Quarterlyreport.pdf")
    #expect(exported.claimedType == Self.pdf)
    #expect(exported.displayName == "Quarterlyreport.pdf")
  }

  @Test("should share an image as its claimed type, from a copy named by that type")
  func sharesImage() async throws {
    let content = jpegContent(20_000)
    try received(
      Self.item, content, kind: .image, mediaType: "image/jpeg", filename: nil,
      conversation: .group)

    let exported = try #require(try await exporter(directory()).export(Self.item, action: .share))

    #expect([UInt8](try Data(contentsOf: exported.url)) == content)
    #expect(exported.url.lastPathComponent.hasPrefix(L10n.string(.attachmentShareNamePhoto) + " "))
    #expect(exported.url.pathExtension == "jpg")
    #expect(exported.claimedType == "image/jpeg")
    #expect(exported.displayName == "file")
  }

  @Test("should export nothing that the policy does not offer")
  func exportsNothingNotOffered() async throws {
    // Given - a PDF in a whistle thread, a PDF still downloading, a PDF whose bytes are text, and an APK
    try received("whistle", pdfContent(2_000), conversation: .whistle)
    try received("downloading", pdfContent(2_000), state: .downloading)
    try received("mismatch", Array("plain words".utf8))
    try received(
      "apk", zipNamed("AndroidManifest.xml"), mediaType: "application/vnd.android.package-archive",
      filename: "app.apk")
    try received(
      "image", jpegContent(2_000), kind: .image, mediaType: "image/jpeg", filename: nil)
    let exporter = exporter(directory())

    // When / Then
    for id in ["whistle", "downloading", "mismatch", "apk"] {
      #expect(try await exporter.export(id, action: .openWith) == nil, "\(id) open with")
      #expect(try await exporter.export(id, action: .share) == nil, "\(id) share")
    }
    #expect(
      try await exporter.export("image", action: .openWith) == nil, "an image opens with nothing")
    #expect(list(exportDir).isEmpty)
  }

  @Test("should offer nothing, and export, share or save nothing, of a view-once item")
  func refusesViewOnce() async throws {
    // Given - a received picture and a received PDF of view-once messages
    try received(
      "picture", jpegContent(2_000), kind: .image, mediaType: "image/jpeg", filename: nil,
      viewOnce: true)
    try received("document", pdfContent(2_000), viewOnce: true)
    let exporter = exporter(directory())

    // When / Then
    for id in ["picture", "document"] {
      #expect(try await exporter.options(id) == .none, "\(id) options")
      #expect(try await exporter.export(id, action: .openWith) == nil, "\(id) open with")
      #expect(try await exporter.export(id, action: .share) == nil, "\(id) share")
      let output = RecordingOutput()
      #expect(try await exporter.writeTo(id, output: output) == false, "\(id) save")
      #expect(output.bytes.isEmpty, "\(id) wrote")
    }
    #expect(list(exportDir).isEmpty)
  }

  @Test("should refuse to export save as a hand-off")
  func refusesSaveHandOff() async throws {
    try received(Self.item, pdfContent(2_000))

    await #expect(throws: NotAHandOffError.self) {
      try await self.exporter(self.directory()).export(Self.item, action: .save)
    }
    #expect(list(exportDir).isEmpty)
  }

  @Test("should decrypt nothing while the session is locked")
  func lockedSession() async throws {
    try received(Self.item, pdfContent(2_000))
    fake.usable = false

    #expect(
      await failure {
        _ = try await self.exporter(self.directory()).export(Self.item, action: .openWith)
      }
        == .sessionClosed)
    #expect(
      await failure { _ = try await self.exporter(self.directory()).options(Self.item) }
        == .sessionClosed)
    #expect(list(exportDir).isEmpty)
  }

  @Test("should delete the copy when the lock comes in the middle of it")
  func lockMidCopy() async throws {
    // Given - three chunks; the lock after the row and the first chunk
    try received(Self.item, pdfContent(3 * NyxBlob.chunkSize))
    session.lock(afterChecks: 2)

    // When
    let reason = await failure {
      _ = try await self.exporter(self.directory()).export(Self.item, action: .openWith)
    }

    // Then
    #expect(reason == .sessionClosed)
    #expect(list(exportDir).isEmpty)
  }

  @Test("should delete the copy when the lock comes after its last chunk")
  func lockAfterLastChunk() async throws {
    // Given - one chunk; the lock after the row and that chunk
    try received(Self.item, pdfContent(2_000))
    session.lock(afterChecks: 2)

    // When
    let reason = await failure {
      _ = try await self.exporter(self.directory()).export(Self.item, action: .openWith)
    }

    // Then
    #expect(reason == .sessionClosed)
    #expect(list(exportDir).isEmpty)
  }

  @Test("should delete the copy of a chunk that does not open")
  func corruptChunk() async throws {
    // Given - the second chunk altered on disk
    try received(Self.item, pdfContent(150_000))
    try flipByte(try fake.files.fileFor(fake.fileName(Self.item)), at: NyxBlob.chunkOffset(1) + 10)

    #expect(
      await failure {
        _ = try await self.exporter(self.directory()).export(Self.item, action: .share)
      }
        == .corrupt)
    #expect(list(exportDir).isEmpty)
  }

  @Test("should delete a copy when the other app returns, and 10 minutes after it was written")
  func deletesCopies() async throws {
    // Given
    try received("a", pdfContent(2_000))
    try received("b", pdfContent(3_000))
    let exporter = exporter(directory())
    let first = try #require(try await exporter.export("a", action: .openWith))
    let second = try #require(try await exporter.export("b", action: .share))
    #expect(list(exportDir).count == 2)

    // When - the first target returns
    exporter.finished(first.url)

    // Then
    #expect(list(exportDir) == [second.url.deletingLastPathComponent().lastPathComponent])

    // When - 10 minutes pass
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ExportDirectory.ttl + .milliseconds(1))

    // Then
    #expect(await waitUntil { self.list(self.exportDir).isEmpty })
  }

  @Test("should expire what a timer missed before it writes a new copy")
  func expiresLeftovers() async throws {
    // Given - a copy left 11 minutes ago by a process that died
    try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
    let leftover = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    try Data(count: 10).write(to: leftover)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-11 * 60)], ofItemAtPath: leftover.path)
    try received(Self.item, pdfContent(2_000))

    // When
    _ = try await exporter(directory()).export(Self.item, action: .openWith)

    // Then
    #expect(!exists(leftover))
    #expect(list(exportDir).count == 1)
  }

  // MARK: - A video in the system player

  @Test("should decrypt a video into a copy the player opens, deleted when the player returns")
  func decryptsVideoForPlayer() async throws {
    // Given - a received MP4 of three chunks
    let content = mp4Content(150_000)
    try received(
      Self.item, content, kind: .video, mediaType: "video/mp4", filename: nil)
    let directory = directory()
    let exporter = exporter(directory)

    // When
    let exported = try #require(try await exporter.export(Self.item, action: .openWith))

    // Then - a copy named at random and .mp4, which `AVURLAsset` needs, served as the claimed type
    #expect([UInt8](try Data(contentsOf: exported.url)) == content)
    #expect(exported.url.pathExtension == "mp4")
    #expect(exported.claimedType == "video/mp4")
    #expect(directory.isServable(exported.url))

    // When - the player returns
    exporter.finished(exported.url)

    // Then - the copy is gone, and not served any more
    #expect(list(exportDir).isEmpty)
    #expect(!directory.isServable(exported.url))
  }

  @Test("should leave no video copy when the lock comes while it is decrypted")
  func lockMidVideoCopy() async throws {
    try received(
      Self.item, mp4Content(3 * NyxBlob.chunkSize), kind: .video, mediaType: "video/mp4",
      filename: nil)
    session.lock(afterChecks: 2)

    let reason = await failure {
      _ = try await self.exporter(self.directory()).export(Self.item, action: .openWith)
    }

    #expect(reason == .sessionClosed)
    #expect(list(exportDir).isEmpty)
  }

  @Test("should offer open with for a video only when its bytes are the MP4 it claims")
  func videoOpensWithOnlyAsMp4() async throws {
    // Given - an MP4, and a QuickTime movie that claims to be one
    try received("mp4", mp4Content(20_000), kind: .video, mediaType: "video/mp4", filename: nil)
    try received(
      "mov", mp4Content(20_000, brand: "qt  "), kind: .video, mediaType: "video/mp4",
      filename: nil)
    let exporter = exporter(directory())

    // Then
    #expect(try await exporter.options("mp4").actions == Self.all)
    #expect(try await exporter.options("mov").actions == [.save])
    #expect(try await exporter.export("mov", action: .openWith) == nil)
    #expect(list(exportDir).isEmpty)
  }

  // MARK: - Save to device

  @Test("should stream the fixture's plaintext into the output stream, with nothing on disk")
  func streamsFixture() async throws {
    // Given - the committed nyx-blob-1 vector of 1 000 bytes, as a received file
    let vector = try BlobVector.size1000()
    try Data(vector.object).write(to: try fake.files.fileFor(fake.fileName(Self.item)))
    fake.setRow(
      AttachmentRecord(
        id: Self.item, messageId: "message-\(Self.item)", conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 0,
        kind: AttachmentKind.file.rawValue, mediaType: Self.octet, filename: "vector.bin",
        size: vector.size, paddedSize: vector.paddedSize, blobId: "blob-\(Self.item)",
        blobKey: vector.key, digest: vector.digest, localFile: fake.fileName(Self.item),
        transferState: TransferState.available.rawValue))
    conversations.withLock {
      $0["message-\(Self.item)"] = ExportMessage(conversation: .direct, viewOnce: false)
    }
    let output = RecordingOutput()

    // When
    let saved = try await exporter(directory()).writeTo(Self.item, output: output)

    // Then
    #expect(saved)
    #expect(output.bytes == vector.plaintext)
    #expect(!exists(exportDir))
    #expect(list(tmp).isEmpty)
  }

  @Test("should save into the document the user created, closing it")
  func savesIntoDocument() async throws {
    // Given
    let content = randomContent(150_000)
    try received(Self.item, content, mediaType: "application/zip", filename: "photos.zip")
    let output = RecordingOutput()
    documents.withLock { $0[Self.document] = output }

    // When
    let saved = try await exporter(directory()).writeTo(Self.item, document: Self.document)

    // Then - an archive is saved, though it never goes to another app
    #expect(saved)
    #expect(output.bytes == content)
    #expect(output.isClosed)
    #expect(discarded.withLock { $0 }.isEmpty)
    #expect(!exists(exportDir))
  }

  @Test("should save nothing in a whistle thread, and discard the document")
  func savesNothingInWhistle() async throws {
    try received(Self.item, pdfContent(2_000), conversation: .whistle)
    let document = RecordingOutput()
    documents.withLock { $0[Self.document] = document }
    let output = RecordingOutput()

    #expect(try await exporter(directory()).writeTo(Self.item, output: output) == false)
    #expect(try await exporter(directory()).writeTo(Self.item, document: Self.document) == false)
    #expect(output.bytes.isEmpty)
    #expect(document.bytes.isEmpty)
    #expect(discarded.withLock { $0 } == [Self.document])
  }

  @Test("should discard the document when the lock stops the save")
  func discardsOnLock() async throws {
    // Given - three chunks; the lock after the row and the first chunk
    try received(Self.item, pdfContent(3 * NyxBlob.chunkSize))
    documents.withLock { $0[Self.document] = RecordingOutput() }
    session.lock(afterChecks: 2)

    // When
    let reason = await failure {
      _ = try await self.exporter(self.directory()).writeTo(Self.item, document: Self.document)
    }

    // Then
    #expect(reason == .sessionClosed)
    #expect(discarded.withLock { $0 } == [Self.document])
  }

  @Test("should fail a save whose document cannot be opened")
  func documentDoesNotOpen() async throws {
    try received(Self.item, pdfContent(2_000))

    await #expect(throws: DocumentUnavailableError.self) {
      try await self.exporter(self.directory()).writeTo(Self.item, document: Self.document)
    }
    #expect(discarded.withLock { $0 } == [Self.document])
  }

  // MARK: - Download of a sent file

  @Test("should save a file this device sent, from its encryption on, as a file it received")
  func savesSentFile() async throws {
    for state in [TransferState.encrypted, .uploading, .uploaded] {
      // Given - a file we sent, in the state it is in
      let id = "sent-\(state.rawValue)"
      let content = pdfContent(150_000)
      try received(id, content, state: state)
      let exporter = exporter(directory())
      let output = RecordingOutput()
      let document = RecordingOutput()
      documents.withLock { $0[Self.document] = document }

      // When
      let options = try await exporter.options(id)
      let saved = try await exporter.writeTo(id, output: output)
      let savedToDocument = try await exporter.writeTo(id, document: Self.document)

      // Then - offered as a download, and written where the user picked, with nothing else on disk
      #expect(
        options.save == SaveDocument(fileName: "Quarterly report.pdf", mediaType: Self.pdf),
        "\(state)")
      #expect(saved && savedToDocument, "\(state)")
      #expect(output.bytes == content, "\(state)")
      #expect(document.bytes == content, "\(state)")
      #expect(document.isClosed, "\(state)")
      #expect(!exists(exportDir), "\(state)")
    }
  }

  @Test("should save a sent file of any type, though it never goes to another app")
  func savesSentFileOfAnyType() async throws {
    // Given - an archive we sent
    let content = zipNamed("notes.txt")
    try received(
      Self.item, content, mediaType: "application/zip", filename: "photos.zip", state: .uploaded)
    let exporter = exporter(directory())
    let output = RecordingOutput()

    // When
    let options = try await exporter.options(Self.item)

    // Then
    #expect(options.actions == [.save])
    #expect(try await exporter.writeTo(Self.item, output: output))
    #expect(output.bytes == content)
    #expect(try await exporter.export(Self.item, action: .openWith) == nil)
    #expect(!exists(exportDir))
  }

  @Test("should save nothing of a sent file that failed or is not prepared, nor in a whistle")
  func savesNothingOfSentFile() async throws {
    try received("failed", pdfContent(2_000), state: .failed)
    try received("preparing", pdfContent(2_000), state: .preparing)
    try received("whistle", pdfContent(2_000), conversation: .whistle, state: .uploaded)
    let exporter = exporter(directory())

    for id in ["failed", "preparing", "whistle"] {
      #expect(try await exporter.options(id) == .none, "\(id)")
      #expect(try await exporter.writeTo(id, output: RecordingOutput()) == false, "\(id)")
      #expect(try await exporter.export(id, action: .openWith) == nil, "\(id)")
    }
    #expect(!exists(exportDir))
  }

  // MARK: - Options

  @Test("should offer by the decrypted bytes")
  func offersByBytes() async throws {
    try received("pdf", pdfContent(2_000))
    try received(
      "text", Array("Plain words, nothing else.".utf8), mediaType: "text/plain",
      filename: "notes.txt")
    try received("disguised", pdfContent(2_000), mediaType: "text/plain", filename: "notes.txt")
    let exporter = exporter(directory())

    #expect(
      try await exporter.options("pdf")
        == ExportOptions(
          actions: Self.all, warning: .otherApp,
          save: SaveDocument(fileName: "Quarterly report.pdf", mediaType: Self.pdf)))
    #expect(
      try await exporter.options("text")
        == ExportOptions(
          actions: Self.all, warning: .otherApp,
          save: SaveDocument(fileName: "notes.txt", mediaType: "text/plain")))
    // Text that is a PDF: saved as the PDF it is, and to no other app
    #expect(
      try await exporter.options("disguised")
        == ExportOptions(
          actions: [.save], warning: .none,
          save: SaveDocument(fileName: "notes.pdf", mediaType: Self.pdf)))
  }

  @Test("should offer a save named and typed by the decrypted bytes, not by the name or the claim")
  func savesByBytes() async throws {
    // Given - a ZIP and an HTML page, both named and claimed as PDFs, and a double extension
    try received("zip", zipNamed("notes.txt"), filename: "report.pdf")
    try received("html", Array("<html><body>Pay here</body></html>".utf8), filename: "invoice.pdf")
    try received(
      "double", zipNamed("notes.txt"), mediaType: "application/zip", filename: "report.pdf.exe")
    let exporter = exporter(directory())

    // Then - each lands as what it is, or as bin, and none goes to another app
    let zip = ExportOptions(
      actions: [.save], warning: .none,
      save: SaveDocument(fileName: "report.zip", mediaType: "application/zip"))
    #expect(try await exporter.options("zip") == zip)
    #expect(
      try await exporter.options("html")
        == ExportOptions(
          actions: [.save], warning: .none,
          save: SaveDocument(fileName: "invoice.bin", mediaType: Self.octet)))
    #expect(try await exporter.options("double") == zip)
  }

  @Test(
    "should offer a save of unnamed media as its kind's word, nothing changed where the bytes fit")
  func unnamedMedia() async throws {
    // Given - a photo, and a voice note whose MP4 brand confirms the audio type it claims
    try received(
      "photo", jpegContent(2_000), kind: .image, mediaType: "image/jpeg", filename: nil)
    try received("voice", mp4Content(2_000), kind: .voice, mediaType: "audio/mp4", filename: nil)
    let exporter = exporter(directory())

    #expect(
      try await exporter.options("photo")
        == ExportOptions(
          actions: [.save, .share], warning: .none,
          save: SaveDocument(
            fileName: "\(L10n.string(.attachmentShareNamePhoto)).jpg", mediaType: "image/jpeg")))
    #expect(
      try await exporter.options("voice")
        == ExportOptions(
          actions: [.save, .share], warning: .none,
          save: SaveDocument(
            fileName: "\(L10n.string(.attachmentShareNameVoice)).m4a", mediaType: "audio/mp4")))
  }

  @Test("should name a save by the sniffed type its row holds, without decrypting it")
  func storedSniffedType() async throws {
    // Given - an archive, which goes to no other app, sniffed as a ZIP when it was downloaded
    try received(
      Self.item, zipNamed("notes.txt"), mediaType: "application/zip", filename: "photos.pdf")
    var row = try #require(fake.row(Self.item))
    row.sniffedType = "application/zip"
    fake.setRow(row)
    // Any decryption would fail: the file is gone
    try deleteFile(Self.item)

    // When
    let options = try await exporter(directory()).options(Self.item)

    // Then
    #expect(
      options
        == ExportOptions(
          actions: [.save], warning: .none,
          save: SaveDocument(fileName: "photos.zip", mediaType: "application/zip")))
  }

  @Test("should sniff the bytes for a save when its row holds no sniffed type this build knows")
  func sniffsForSave() async throws {
    // Given - an archive claim whose bytes are a PDF: no sniffed type stored, and one from a later build
    try received("none", pdfContent(2_000), mediaType: "application/zip", filename: "photos.zip")
    try received("later", pdfContent(2_000), mediaType: "application/zip", filename: "photos.zip")
    var later = try #require(fake.row("later"))
    later.sniffedType = "application/x-later"
    fake.setRow(later)
    try received("gone", pdfContent(2_000), mediaType: "application/zip", filename: "photos.zip")
    try deleteFile("gone")
    let exporter = exporter(directory())

    // Then - the bytes decide, and an item whose bytes do not open offers nothing
    let saveOnly = ExportOptions(
      actions: [.save], warning: .none,
      save: SaveDocument(fileName: "photos.pdf", mediaType: Self.pdf))
    #expect(try await exporter.options("none") == saveOnly)
    #expect(try await exporter.options("later") == saveOnly)
    #expect(await failure { _ = try await exporter.options("gone") } == .missing)
  }

  @Test(
    "should hand off with the claimed type and the name as sent, while the save takes what the bytes are"
  )
  func handOffAsSent() async throws {
    // Given - a PDF that offers everything, whose name borrows an extension before its own
    try received(Self.item, pdfContent(2_000), filename: "report.exe.pdf")
    let exporter = exporter(directory())

    // When
    let options = try await exporter.options(Self.item)
    let exported = try #require(try await exporter.export(Self.item, action: .share))

    // Then - Open with and Share are as they were; only the save's name changes
    #expect(
      options
        == ExportOptions(
          actions: Self.all, warning: .otherApp,
          save: SaveDocument(fileName: "report.pdf", mediaType: Self.pdf)))
    #expect(exported.claimedType == Self.pdf)
    #expect(exported.displayName == "report.exe.pdf")
  }

  @Test("should offer nothing for a whistle item or one that is not here, without decrypting it")
  func offersNothing() async throws {
    try received("whistle", pdfContent(2_000), conversation: .whistle)
    try received("remote", pdfContent(2_000), state: .remote)
    let exporter = exporter(directory())
    // Any decryption would fail: the files are gone
    try deleteFile("whistle")
    try deleteFile("remote")

    #expect(try await exporter.options("whistle") == .none)
    #expect(try await exporter.options("remote") == .none)
    #expect(try await exporter.options("gone") == .none)
  }
}

/// The committed `nyx-blob-1` vector `size_1000` of `blob_fixture.json`: nyx-android's
/// `BlobFixture.positive("size_1000")`.
private struct BlobVector {
  let key: Data
  let size: Int64
  let paddedSize: Int64
  let digest: Data
  let object: [UInt8]
  let plaintext: [UInt8]

  static func size1000() throws -> BlobVector {
    let json = try JSONSerialization.jsonObject(with: Fixtures.data("blob_fixture.json"))
    guard let root = json as? [String: Any], let positives = root["positive"] as? [[String: Any]],
      let vector = positives.first(where: { $0["name"] as? String == "size_1000" }),
      let key = (vector["key_hex"] as? String).flatMap(hex),
      let size = vector["size"] as? Int, let paddedSize = vector["padded_size"] as? Int,
      let digest = (vector["digest_hex"] as? String).flatMap(hex),
      let object = (vector["object_hex"] as? String).flatMap(hex),
      let plaintext = (vector["plaintext_hex"] as? String).flatMap(hex)
    else { throw TestFailure("size_1000 is not in the fixture") }
    return BlobVector(
      key: Data(key), size: Int64(size), paddedSize: Int64(paddedSize), digest: Data(digest),
      object: object, plaintext: plaintext)
  }

  private static func hex(_ text: String) -> [UInt8]? {
    let digits = Array(text.utf8)
    guard digits.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(digits.count / 2)
    for index in stride(from: 0, to: digits.count, by: 2) {
      guard let byte = UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16)
      else { return nil }
      bytes.append(byte)
    }
    return bytes
  }
}
