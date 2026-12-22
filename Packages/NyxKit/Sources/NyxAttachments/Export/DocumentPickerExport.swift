import Foundation
import NyxDomain
import UIKit

/// Shows the document picker that saves a copy of a file where the user picks:
/// `DocumentPickerPresenter` outside tests.
@MainActor
public protocol DocumentExportPresenting: AnyObject {
  /// Shows the document picker exporting a copy of `file`, and returns once it is gone: true when
  /// the user picked where the copy went, false when they cancelled, it went otherwise, or it could
  /// not be shown.
  func presentExport(of file: URL) async -> Bool
}

/// "Save to device" (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`")
/// through the document picker: the iOS counterpart of nyx-android's SAF `CreateDocument` followed
/// by `ExportAttachmentRequest.save`. The picker on iOS exports a file that exists, so the item is
/// first written into a document of its own in `ExportDirectory`, named as `SavedDocuments` named
/// it, the same way Android writes into the document the user created
/// (`AttachmentExportRepository.save`); the picker then copies that document where the user picks,
/// and the document is deleted once the picker is gone, whatever happened there. The lock, a start
/// and a logout empty the export directory, and with it a document still waiting there.
@MainActor
public final class DocumentPickerExport {
  private let exports: any AttachmentExportRepository
  private let directory: ExportDirectory
  private let presenter: any DocumentExportPresenting

  public init(
    exports: any AttachmentExportRepository, directory: ExportDirectory,
    presenter: any DocumentExportPresenting
  ) {
    self.exports = exports
    self.directory = directory
    self.presenter = presenter
  }

  /// Saves `attachmentId` as `document`, the save its options named.
  ///
  /// - Returns: `ExportAttachmentResult.saved` once the user picked where it went;
  ///   `ExportAttachmentResult.refused` as the save refused, with nothing shown; nil when the user
  ///   cancelled the picker, or it was gone or not shown without their pick.
  /// - Throws: what the file system throws when the document cannot be made; what the save
  ///   throws.
  public func save(attachmentId: String, as document: SaveDocument) async throws
    -> ExportAttachmentResult?
  {
    let file = try directory.newDocument(named: document.fileName)
    defer { directory.delete(file) }
    let result = try await exports.save(
      attachmentId: attachmentId, documentUri: file.absoluteString)
    guard result == .saved else { return result }
    return await presenter.presentExport(of: file) ? .saved : nil
  }
}

/// The document picker of UIKit, exporting a copy over the topmost view controller `host` gives.
/// One shows at a time: an export while one is up answers false at once, as does one UIKit does
/// not present, and one gone without the user's pick or cancel, as after a dismissal in code.
@MainActor
public final class DocumentPickerPresenter: NSObject, DocumentExportPresenting,
  UIDocumentPickerDelegate
{
  private let host: () -> UIViewController?
  private let presentSheet: PresentSheet
  /// The picker up now, and what answers its export.
  private var pending: (picker: ObjectIdentifier, answer: ResumeOnce<Bool>)?

  public convenience init(host: @escaping () -> UIViewController?) {
    self.init(host: host, presentSheet: SheetPresentation.present)
  }

  /// A presenter that shows its pickers through `presentSheet`.
  init(host: @escaping () -> UIViewController?, presentSheet: @escaping PresentSheet) {
    self.host = host
    self.presentSheet = presentSheet
  }

  public func presentExport(of file: URL) async -> Bool {
    guard pending == nil, let host = host() else { return false }
    let top = SheetPresentation.top(of: host)
    let saved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      let answer = ResumeOnce(continuation)
      let picker = Self.picker(for: file)
      picker.delegate = self
      pending = (ObjectIdentifier(picker), answer)
      presentSheet(picker, top) { answer.resume(false) }
    }
    pending = nil
    return saved
  }

  /// The picker exporting a copy of `file`, under its name with its extension shown.
  static func picker(for file: URL) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    picker.shouldShowFileExtensions = true
    return picker
  }

  public func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    finish(controller, true)
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(controller, false)
  }

  /// Answers the export of `controller`, when it is the picker up now.
  private func finish(_ controller: UIDocumentPickerViewController, _ saved: Bool) {
    guard let pending, pending.picker == ObjectIdentifier(controller) else { return }
    pending.answer.resume(saved)
  }
}
