import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import UIKit

@testable import NyxAttachments

/// `DocumentPickerExport` (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): "Save to device" through the document picker, the iOS
/// counterpart of nyx-android's SAF `CreateDocument` and `SavedDocuments`' names. The item is
/// written into a document of its own in the export directory, named as the save's options say, the
/// picker exports a copy of it where the user picks, and the document is deleted once the picker is
/// gone, whatever happened there. iOS only, against a stand-in for the picker; one case saves an
/// item of the real SQLCipher database through the app's exporter. The cases of
/// `DocumentPickerPresenter` check what the picker answers: the user's pick or cancel, one picker
/// at a time, and false for one gone or never shown without them.
@MainActor
@Suite("DocumentPickerExport", .timeLimit(.minutes(1)))
final class DocumentPickerExportTests {
  private static let item = "item-1"

  private let folder = TemporaryFolder()
  private let exports = FakeExportRepository()
  private let picker = FakeDocumentExportPicker()

  private var exportDir: URL {
    folder.url.appending(path: "tmp/exports", directoryHint: .isDirectory)
  }

  private func directory() -> ExportDirectory {
    ExportDirectory(
      directory: exportDir, clock: TestClock(), wallNow: { Date() }, elapsedRealtime: { .zero })
  }

  private func list() -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: exportDir.path(percentEncoded: false)))
      ?? []
  }

  @Test(
    "should write the save into a document named as its options say, hand it to the picker, and delete it once the picker is gone"
  )
  func saves() async throws {
    let export = DocumentPickerExport(exports: exports, directory: directory(), presenter: picker)

    let result = try await export.save(
      attachmentId: Self.item,
      as: SaveDocument(fileName: "report.pdf", mediaType: "application/pdf"))

    #expect(result == .saved)
    let saves = exports.saves
    try #require(saves.count == 1 && picker.exported.count == 1)
    #expect(saves[0].attachmentId == Self.item)
    let file = picker.exported[0].file
    #expect(saves[0].documentUri == file.absoluteString)
    #expect(file.lastPathComponent == "report.pdf")
    #expect(
      file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
        == exportDir.standardizedFileURL)
    #expect(picker.exported[0].bytes == Data("saved".utf8))
    #expect(list().isEmpty, "the document and its folder are gone")
  }

  @Test("should show no picker for a save that is refused, and delete the document")
  func refused() async throws {
    exports.answerSave(.refused(reason: .locked))
    let export = DocumentPickerExport(exports: exports, directory: directory(), presenter: picker)

    let result = try await export.save(
      attachmentId: Self.item,
      as: SaveDocument(fileName: "report.pdf", mediaType: "application/pdf"))

    #expect(result == .refused(reason: .locked))
    #expect(picker.exported.isEmpty)
    #expect(list().isEmpty)
  }

  @Test("should report a cancelled picker as no save, and delete the document")
  func cancelled() async throws {
    picker.picked = false
    let export = DocumentPickerExport(exports: exports, directory: directory(), presenter: picker)

    let result = try await export.save(
      attachmentId: Self.item,
      as: SaveDocument(fileName: "photo.jpg", mediaType: "image/jpeg"))

    #expect(result == nil)
    #expect(picker.exported.count == 1)
    #expect(list().isEmpty)
  }

  @Test("should save an item of the database through the app's exporter into the picker's document")
  func savesThroughAppExporter() async throws {
    // Given - a received PDF of three chunks in a direct conversation of the real database
    let db = try TransferTestDatabase()
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testReceivedMessage("message-\(Self.item)"))
    let fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
    let content = pdfContent(150_000)
    try fake.putItem(
      Self.item, content, kind: .file, mediaType: "application/pdf", filename: "report.pdf")
    let messages = db.messages
    let conversations = db.conversations
    let directory = directory()
    let exporter = AttachmentExporter(
      store: fake.store, messageStore: { messages }, conversationStore: { conversations },
      directory: directory)
    let repository = AttachmentExportRepositoryImpl(exporter: exporter)
    let options = try await repository.options(attachmentId: Self.item)
    let save = try #require(options.save)

    // When
    let result = try await DocumentPickerExport(
      exports: repository, directory: directory, presenter: picker
    ).save(attachmentId: Self.item, as: save)

    // Then
    #expect(result == .saved)
    #expect(save == SaveDocument(fileName: "report.pdf", mediaType: "application/pdf"))
    try #require(picker.exported.count == 1)
    #expect(picker.exported[0].file.lastPathComponent == "report.pdf")
    #expect(picker.exported[0].bytes == Data(content))
    #expect(list().isEmpty)
  }

  // MARK: - The document picker of UIKit

  @Test(
    "should answer the pick or the cancel of the picker up, over the topmost view controller, and false at once for a second one"
  )
  func pickerAnswers() async throws {
    let sheets = FakeSheetPresentation()
    let host = UIViewController()
    let presenter = DocumentPickerPresenter(host: { host }, presentSheet: sheets.present)
    let file = try document()

    let first = Task { await presenter.presentExport(of: file) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    #expect(await presenter.presentExport(of: file) == false)
    #expect(sheets.shown.count == 1, "no second picker while one is up")
    let picker = try #require(sheets.shown[0].sheet as? UIDocumentPickerViewController)
    #expect(sheets.shown[0].host === host)
    #expect(picker.delegate === presenter)
    presenter.documentPicker(picker, didPickDocumentsAt: [file])
    #expect(await first.value)

    let second = Task { await presenter.presentExport(of: file) }
    #expect(await waitUntil { sheets.shown.count == 2 })
    let next = try #require(sheets.shown[1].sheet as? UIDocumentPickerViewController)
    presenter.documentPicker(picker, didPickDocumentsAt: [file])
    presenter.documentPickerWasCancelled(next)
    #expect(await second.value == false, "the first picker answers no later export")
  }

  @Test("should answer false for a picker gone without the user's pick or cancel")
  func pickerGone() async throws {
    let sheets = FakeSheetPresentation()
    let host = UIViewController()
    let presenter = DocumentPickerPresenter(host: { host }, presentSheet: sheets.present)
    let file = try document()

    let pending = Task { await presenter.presentExport(of: file) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    sheets.shown[0].gone()

    #expect(await pending.value == false)
  }

  @Test(
    "should report a picker UIKit does not present as no save, at once, and delete the document"
  )
  func pickerNotPresented() async throws {
    // A view controller out of any window, which UIKit presents nothing over
    let presenter = DocumentPickerPresenter(host: { UIViewController() })
    let export = DocumentPickerExport(
      exports: exports, directory: directory(), presenter: presenter)

    let result = try await export.save(
      attachmentId: Self.item,
      as: SaveDocument(fileName: "report.pdf", mediaType: "application/pdf"))

    #expect(result == nil)
    #expect(exports.saves.count == 1)
    #expect(list().isEmpty)
  }

  @Test("should keep the document until the picker's delegate answers when UIKit presents it late")
  func keepsDocumentUntilLatePicker() async throws {
    let host = RecordingHost()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    window.rootViewController = host
    window.makeKeyAndVisible()
    let presenter = DocumentPickerPresenter(host: { host })
    let export = DocumentPickerExport(
      exports: exports, directory: directory(), presenter: presenter)

    let save = Task {
      try await export.save(
        attachmentId: Self.item,
        as: SaveDocument(fileName: "report.pdf", mediaType: "application/pdf"))
    }
    #expect(await waitUntil { host.presented.count == 1 })
    let picker = try #require(host.presented.first as? UIDocumentPickerViewController)

    #expect(list().count == 1, "the picker is still coming up, so the document stays")
    presenter.documentPicker(picker, didPickDocumentsAt: [])

    #expect(try await save.value == .saved)
    #expect(list().isEmpty)
  }

  /// A host whose presentation UIKit has not finished: it only records what it is asked to show.
  private final class RecordingHost: UIViewController {
    private(set) var presented: [UIViewController] = []

    override func present(
      _ viewControllerToPresent: UIViewController, animated flag: Bool,
      completion: (() -> Void)? = nil
    ) {
      presented.append(viewControllerToPresent)
    }
  }

  /// A document in the export directory, as the picker is given one.
  private func document() throws -> URL {
    let file = try directory().newDocument(named: "report.pdf")
    try Data("saved".utf8).write(to: file)
    return file
  }
}
