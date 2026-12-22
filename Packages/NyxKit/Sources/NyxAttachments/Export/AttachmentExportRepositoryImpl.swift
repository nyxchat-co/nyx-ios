import Foundation
import NyxDomain
import NyxFoundation

/// What `AttachmentExportRepositoryImpl` asks of `AttachmentExporter`, which a test stands in for.
protocol AttachmentExporting: Sendable {
  func options(_ attachmentId: String) async throws -> ExportOptions
  func export(_ attachmentId: String, action: ExportAction) async throws -> ExportedFile?
  func writeTo(_ attachmentId: String, document: URL) async throws -> Bool
  func finished(_ url: URL)
}

extension AttachmentExporter: AttachmentExporting {}

/// `AttachmentExportRepository` over `AttachmentExporter`: the exporter's copy becomes an
/// `ExportHandoff` with its URL as text, and each way an export fails an `ExportRefusal`, so no
/// data type reaches the domain or the UI. A failure is logged by its reason or type only.
public final class AttachmentExportRepositoryImpl: AttachmentExportRepository {
  private let exporter: any AttachmentExporting
  private let log = NyxLog(.attachments)

  public convenience init(exporter: AttachmentExporter) {
    self.init(exporting: exporter)
  }

  init(exporting exporter: any AttachmentExporting) {
    self.exporter = exporter
  }

  /// Nothing is offered for an item whose content does not open, locked or not.
  public func options(attachmentId: String) async throws -> ExportOptions {
    do {
      return try await exporter.options(attachmentId)
    } catch let error where Self.isIOError(error) {
      return .none
    }
  }

  public func deliver(attachmentId: String, action: ExportAction) async throws
    -> ExportAttachmentResult
  {
    try await refusing {
      guard let exported = try await exporter.export(attachmentId, action: action) else {
        return .refused(reason: .notOffered)
      }
      return .handedOff(
        ticket: ExportHandoff(
          action: action, contentUri: exported.url.absoluteString,
          mediaType: exported.claimedType, displayName: exported.displayName))
    }
  }

  public func save(attachmentId: String, documentUri: String) async throws
    -> ExportAttachmentResult
  {
    try await refusing {
      guard let document = URL(string: documentUri) else { throw DocumentUnavailableError() }
      return try await exporter.writeTo(attachmentId, document: document)
        ? .saved : .refused(reason: .notOffered)
    }
  }

  public func finished(ticket: ExportHandoff) async throws {
    guard let url = URL(string: ticket.contentUri) else { return }
    exporter.finished(url)
  }

  /// `block`'s result, or the refusal its failure stands for.
  private func refusing(_ block: () async throws -> ExportAttachmentResult) async throws
    -> ExportAttachmentResult
  {
    do {
      return try await block()
    } catch let error as AttachmentViewError {
      log.warning("Export refused: \(error.reason.rawValue)")
      return .refused(reason: Self.refusal(error.reason))
    } catch let error where Self.isIOError(error) {
      // The type only: a message can name a path
      log.warning("Export failed: \(errorTypeName(error))")
      return .refused(reason: .failed)
    }
  }

  private static func refusal(_ reason: AttachmentViewError.Reason) -> ExportRefusal {
    switch reason {
    case .sessionClosed: .locked
    case .missing, .notAvailable: .notAvailable
    case .typeMismatch: .notOffered
    case .corrupt, .stalled, .undecodable: .failed
    }
  }

  /// Whether `error` is one Kotlin's `IOException` stands for: an `AttachmentViewError`, a
  /// document that does not open, or what the file system throws. A cancellation is not one.
  static func isIOError(_ error: any Error) -> Bool {
    if error is AttachmentViewError || error is DocumentUnavailableError { return true }
    if error is CocoaError || error is POSIXError { return true }
    let domain = (error as NSError).domain
    return domain == NSCocoaErrorDomain || domain == NSPOSIXErrorDomain
  }
}
