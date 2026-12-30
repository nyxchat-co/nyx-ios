import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxPersistence
import NyxProtocol

/// A document a save was asked to write into that cannot be opened: Kotlin's
/// `IOException("The document has no stream")`.
struct DocumentUnavailableError: Error, Equatable, Sendable, CustomStringConvertible {
  var description: String { "The document has no stream" }
}

/// Where a save's plaintext goes: Kotlin's `OutputStream`, a `FileHandle` outside tests.
protocol ExportOutput: AnyObject {
  func write<T: DataProtocol>(contentsOf data: T) throws
  func close() throws
}

extension FileHandle: ExportOutput {}

/// `ExportAction.save` asked of a hand-off, which a save is not: Kotlin's
/// `IllegalArgumentException`.
struct NotAHandOffError: Error, Equatable, Sendable, CustomStringConvertible {
  var description: String { "Save to device is no hand-off" }
}

/// What the exporter needs of an item's message: the kind of its conversation, and whether it is
/// view once, which lets nothing out (`ExportPolicy`).
struct ExportMessage: Equatable, Sendable {
  let conversation: ConversationType
  let viewOnce: Bool
}

/// Takes a received item out of the app (`docs/protocols/attachments.md`, "On the device"), as
/// `ExportPolicy` allows.
///
/// - **"Open with" and "Share"** (`export(_:action:)`) decrypt the item into a copy in
///   `ExportDirectory`, named at random with the extension of its claimed type, and hand out the
///   copy's URL, the claimed type and the sanitised name. `ExportShareSheet` builds the share
///   sheet that offers it to the one app the user picks. The copy goes when the app returns
///   (`finished(_:)`), 10 minutes after it was written at the latest, and at the app lock.
/// - **"Save to device"** (`writeTo(_:document:)`) streams the plaintext into the document a save
///   writes, which `options(_:)` named and typed by what the bytes are (`SavedDocuments`): on iOS
///   the one `DocumentPickerExport` makes in the export directory and hands the document picker.
///   Nothing is written anywhere else.
/// - **The checks.** Each call reads the item's row afresh and asks the policy again, whatever the
///   UI showed. What may go to another app depends on the bytes, so its first bytes are decrypted
///   and sniffed first, and nothing is written for an action the policy does not offer.
/// - **The session.** The row is read under the session check, every chunk is decrypted under it
///   (`BlobPlaintextSource`), and a copy is checked against it once more after its last chunk: a
///   lock at any point leaves no copy behind, and a document whose save it stopped is deleted.
///
/// No log line names an item, a file, a URL or a type.
public final class AttachmentExporter: Sendable {
  private let store: AttachmentViewStore
  private let messageOf: @Sendable (String) async throws -> ExportMessage?
  private let cipher: BlobCipher
  private let directory: ExportDirectory
  private let openDocument: @Sendable (URL) throws -> (any ExportOutput)?
  private let discardDocument: @Sendable (URL) throws -> Void
  private let log = NyxLog(.attachments)

  /// The app's exporter, finding an item's message and conversation through `messageStore` and
  /// `conversationStore`, built on their first read.
  public convenience init(
    store: AttachmentViewStore,
    messageStore: @escaping @Sendable () throws -> MessageStore,
    conversationStore: @escaping @Sendable () throws -> ConversationStore,
    directory: ExportDirectory,
    cipher: BlobCipher = BlobCipher()
  ) {
    self.init(
      store: store,
      messageOf: { messageId in
        guard let message = try await messageStore().getMessageById(messageId),
          let conversation = try await conversationStore().getConversationById(
            message.conversationId),
          let type = ConversationType.allCases.first(where: {
            KotlinText.equals($0.rawValue, conversation.type)
          })
        else { return nil }
        return ExportMessage(conversation: type, viewOnce: message.viewOnce)
      },
      cipher: cipher,
      directory: directory,
      openDocument: Self.openForWriting,
      discardDocument: { try FileManager.default.removeItem(at: $0) })
  }

  init(
    store: AttachmentViewStore,
    messageOf: @escaping @Sendable (String) async throws -> ExportMessage?,
    cipher: BlobCipher = BlobCipher(),
    directory: ExportDirectory,
    openDocument: @escaping @Sendable (URL) throws -> (any ExportOutput)?,
    discardDocument: @escaping @Sendable (URL) throws -> Void
  ) {
    self.store = store
    self.messageOf = messageOf
    self.cipher = cipher
    self.directory = directory
    self.openDocument = openDocument
    self.discardDocument = discardDocument
  }

  /// What `attachmentId` offers, with the document a save of it creates (`SavedDocuments`). Its
  /// first bytes are decrypted and sniffed when they decide it: for an available item of a direct
  /// or group conversation that could go to another app, and for a save whose row holds no sniffed
  /// type this build knows. Otherwise the save takes the type the download sniffed.
  ///
  /// - Throws: `AttachmentViewError` when the session is locked, or the item's content does not
  ///   open.
  func options(_ attachmentId: String) async throws -> ExportOptions {
    guard let item = try await item(attachmentId), item.whole else { return .none }
    let sniffed = item.mayGoToOtherApps ? try sniffNow(item) : nil
    var options = Self.decide(item, sniffed)
    if !options.actions.contains(.save) { return options }
    let saved = try sniffed ?? item.storedSniffedType ?? sniffNow(item)
    options.save = SavedDocuments.of(
      kind: item.kind, claimedType: item.row.mediaType, sniffedType: saved,
      filename: item.row.filename)
    return options
  }

  /// "Open with" or "Share" of `attachmentId`: decrypts it into a new copy in the export
  /// directory, after deleting what expired there.
  ///
  /// - Returns: the copy's URL, the claimed type and the sanitised name; nil, with nothing
  ///   written, when the policy does not offer `action` for the item.
  /// - Throws: `NotAHandOffError` for `ExportAction.save`, which is `writeTo(_:document:)`;
  ///   `AttachmentViewError` when the session is locked or locks before the copy is complete, the
  ///   item has no file, or a chunk does not open; what the file system throws when the copy
  ///   cannot be written. The copy is deleted either way.
  func export(_ attachmentId: String, action: ExportAction) async throws -> ExportedFile? {
    if action == .save { throw NotAHandOffError() }
    directory.expire()
    guard let item = try await item(attachmentId), item.whole, item.mayGoToOtherApps else {
      return nil
    }
    let source = try open(item.row)
    defer { source.close() }
    var head = try Self.head(source, size: item.row.size)
    defer { head.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    if !Self.decide(item, MediaSniffer.sniff(head)).actions.contains(action) { return nil }
    let copy = try directory.newFile(
      Self.extensions[CodeUnitKey(item.row.mediaType)],
      named: Self.shareName(item.row, kind: item.kind))
    do {
      let output = try FileHandle(forWritingTo: copy)
      defer { try? output.close() }
      try head.withUnsafeBytes { try output.write(contentsOf: $0) }
      try Self.copy(source, output)
      // A lock after the last chunk leaves no copy either
      try store.requireSession()
      directory.track(copy, copy)
      return ExportedFile(
        url: copy, claimedType: item.row.mediaType, displayName: Self.displayName(item.row))
    } catch {
      directory.delete(copy)
      throw error
    }
  }

  /// "Save to device" of `attachmentId`: streams its plaintext into `output`, which the caller
  /// opened and closes.
  ///
  /// - Returns: false, with nothing written, when the policy does not offer saving the item.
  /// - Throws: `AttachmentViewError` when the session is locked or locks before the end, the item
  ///   has no file, or a chunk does not open; what `output` throws when it cannot be written.
  func writeTo(_ attachmentId: String, output: any ExportOutput) async throws -> Bool {
    guard let source = try await openForSave(attachmentId) else { return false }
    defer { source.close() }
    try Self.copy(source, output)
    return true
  }

  /// "Save to device" of `attachmentId` into `document`, the document a save writes: it is opened,
  /// written from its start and closed here. A save that does not happen, for any reason, deletes
  /// the document, so no empty or partial file stays where the user would find it.
  ///
  /// - Returns: false when the policy does not offer saving the item.
  /// - Throws: as `writeTo(_:output:)` does; `DocumentUnavailableError` or what the file system
  ///   throws when the document cannot be opened or written.
  func writeTo(_ attachmentId: String, document: URL) async throws -> Bool {
    do {
      guard let source = try await openForSave(attachmentId) else {
        discard(document)
        return false
      }
      defer { source.close() }
      guard let output = try openDocument(document) else { throw DocumentUnavailableError() }
      defer { try? output.close() }
      try Self.copy(source, output)
      return true
    } catch {
      discard(document)
      throw error
    }
  }

  /// The other app returned from `url`: its copy is deleted now, with whatever else expired.
  func finished(_ url: URL) {
    directory.remove(url)
    directory.expire()
  }

  /// `attachmentId`'s content when the policy offers saving it, or nil.
  private func openForSave(_ attachmentId: String) async throws -> BlobPlaintextSource? {
    guard let item = try await item(attachmentId), item.whole else { return nil }
    if !Self.decide(item, nil).actions.contains(.save) { return nil }
    return try open(item.row)
  }

  /// An item's row, its kind, and its message's conversation and view-once mark, read under the
  /// session check.
  private struct Item {
    let row: AttachmentRecord
    let kind: AttachmentKind
    let message: ExportMessage

    /// Whether its file holds its whole object, under a key.
    var whole: Bool { row.readability == .whole }

    /// Whether its bytes could still let it go to another app: something is offered without
    /// them, and its claim is one that can go. Only then are they decrypted to be sniffed.
    var mayGoToOtherApps: Bool {
      !AttachmentExporter.decide(self, nil).actions.isEmpty
        && ExportPolicy.mayGoToOtherApps(kind: kind, claimedType: row.mediaType)
    }

    /// What the download sniffed its first bytes as; nil when it stored nothing, or a
    /// type this build does not know.
    var storedSniffedType: SniffedType? {
      guard let stored = row.sniffedType else { return nil }
      return SniffedType.allCases.first { KotlinText.equals($0.mediaType, stored) }
    }
  }

  /// `attachmentId`'s row and message; nil when either is gone or its kind is unknown.
  private func item(_ attachmentId: String) async throws -> Item? {
    guard let row = try await store.item(attachmentId),
      let kind = AttachmentKind.allCases.first(where: { KotlinText.equals($0.rawValue, row.kind) }),
      let message = try await messageOf(row.messageId)
    else { return nil }
    return Item(row: row, kind: kind, message: message)
  }

  private func open(_ row: AttachmentRecord) throws -> BlobPlaintextSource {
    try BlobPlaintextSource.open(row, store: store, cipher: cipher)
  }

  /// What `item`'s first bytes are, decrypted for this alone.
  private func sniffNow(_ item: Item) throws -> SniffedType {
    let source = try open(item.row)
    defer { source.close() }
    var head = try Self.head(source, size: item.row.size)
    defer { head.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return MediaSniffer.sniff(head)
  }

  private func discard(_ document: URL) {
    do {
      try discardDocument(document)
    } catch {
      // A document that cannot be deleted stays; the type only
      log.warning("Unsaved document not deleted: \(errorTypeName(error))")
    }
  }

  /// What `item` offers with its first bytes sniffed as `sniffed`, or not read for nil.
  private static func decide(_ item: Item, _ sniffed: SniffedType?) -> ExportOptions {
    guard
      let state = TransferState.allCases.first(where: {
        KotlinText.equals($0.rawValue, item.row.transferState)
      })
    else { return .none }
    return ExportPolicy.decide(
      kind: item.kind, claimedType: item.row.mediaType, sniffedType: sniffed,
      filename: item.row.filename, conversation: item.message.conversation, state: state,
      viewOnce: item.message.viewOnce)
  }

  /// The first `min(size, MediaSniffer.headSize)` bytes of `source`, read from its start.
  private static func head(_ source: BlobPlaintextSource, size: Int64) throws -> [UInt8] {
    var head = [UInt8](repeating: 0, count: Int(min(size, Int64(MediaSniffer.headSize))))
    var filled = 0
    while filled < head.count {
      let read = try head.withUnsafeMutableBytes {
        try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]))
      }
      if read <= 0 { break }
      filled += read
    }
    return Array(head[..<filled])
  }

  /// The rest of `source` into `output`, in pieces of `copyBytes`, each zeroed once written.
  private static func copy(_ source: BlobPlaintextSource, _ output: any ExportOutput) throws {
    var buffer = [UInt8](repeating: 0, count: copyBytes)
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    while true {
      let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
      if count <= 0 { return }
      try buffer.withUnsafeBytes {
        try output.write(contentsOf: UnsafeRawBufferPointer(rebasing: $0[..<count]))
      }
    }
  }

  /// Opens `document` for writing from its start, cutting what it held: Kotlin's
  /// `openOutputStream(uri, "wt")`. A security-scoped URL is accessed for the call.
  private static func openForWriting(_ document: URL) throws -> (any ExportOutput)? {
    let scoped = document.startAccessingSecurityScopedResource()
    defer { if scoped { document.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forWritingTo: document)
    try handle.truncate(atOffset: 0)
    return handle
  }

  private static func displayName(_ row: AttachmentRecord) -> String {
    FilenameSanitizer.sanitize(row.filename ?? FilenameSanitizer.fallback)
  }

  /// The name a shared copy shows in the share sheet: the item's sanitised name, or for an item
  /// without one `Nyx photo 2026-12-16 19.58.jpg`, the kind's localised phrase and the time of the share in
  /// the user's locale format. Never a contact, a conversation or an id.
  static func shareName(
    _ row: AttachmentRecord, kind: AttachmentKind, now: Date = Date(), locale: Locale = L10n.locale
  ) -> String {
    var name: String
    var named = true
    if let filename = row.filename, !KotlinText.isBlank(filename) {
      name = FilenameSanitizer.sanitize(filename)
    } else {
      named = false
      let word =
        switch kind {
        case .image: L10n.string(.attachmentShareNamePhoto)
        case .video: L10n.string(.attachmentShareNameVideo)
        case .voice: L10n.string(.attachmentShareNameVoice)
        case .file: L10n.string(.attachmentShareNameFile)
        }
      let template =
        DateFormatter.dateFormat(
          fromTemplate: "yyyyMMdd HHmm", options: 0, locale: locale) ?? "yyyy-MM-dd HH.mm"
      let formatter = DateFormatter()
      formatter.locale = locale
      formatter.dateFormat = template
      let stamp = formatter.string(from: now)
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: ".")
        .replacingOccurrences(of: ",", with: "")
      name = "\(word) \(stamp)"
    }
    if let fileExtension = extensions[CodeUnitKey(row.mediaType)],
      !named || URL(fileURLWithPath: name).pathExtension.isEmpty
    {
      name += ".\(fileExtension)"
    }
    return FilenameSanitizer.sanitize(name)
  }

  private static let copyBytes = 64 * 1024

  /// The claimed types the policy lets go to another app, by the extension their copy carries.
  private static let extensions: [CodeUnitKey: String] = [
    CodeUnitKey(SniffedType.pdf.mediaType): "pdf",
    CodeUnitKey(SniffedType.text.mediaType): "txt",
    CodeUnitKey(SniffedType.docx.mediaType): "docx",
    CodeUnitKey(SniffedType.xlsx.mediaType): "xlsx",
    CodeUnitKey(SniffedType.pptx.mediaType): "pptx",
    CodeUnitKey(SniffedType.odt.mediaType): "odt",
    CodeUnitKey(SniffedType.ods.mediaType): "ods",
    CodeUnitKey(SniffedType.odp.mediaType): "odp",
    CodeUnitKey(SniffedType.odg.mediaType): "odg",
    CodeUnitKey(SniffedType.jpeg.mediaType): "jpg",
    CodeUnitKey(SniffedType.png.mediaType): "png",
    CodeUnitKey(SniffedType.mp4.mediaType): "mp4",
    CodeUnitKey(SniffedType.m4a.mediaType): "m4a",
  ]
}
