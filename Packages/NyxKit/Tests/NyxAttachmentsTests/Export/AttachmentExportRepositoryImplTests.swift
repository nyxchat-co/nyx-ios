import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AttachmentExportRepositoryImpl`: the exporter's copy becomes the domain's `ExportHandoff`, its
/// URL as text, and each way an export fails becomes an `ExportRefusal`, so no data type reaches
/// the domain or the UI. The port of nyx-android's `AttachmentExportRepositoryImplTest`, case for
/// case, against a stand-in for the exporter.
@Suite("AttachmentExportRepositoryImpl")
struct AttachmentExportRepositoryImplTests {
  private static let item = "item-1"
  private static let pdf = "application/pdf"
  private static let url = URL(
    filePath: "/var/mobile/tmp/exports/0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
  private static let document = URL(
    filePath: "/var/mobile/tmp/exports/7d3c0a52-0e5b-4a43-a0a6-6b5f0d3c11a4/report.pdf")

  /// A stand-in for the exporter: each call answers what the test set, or throws it.
  final class FakeExporter: AttachmentExporting {
    private struct State {
      var options: Result<ExportOptions, any Error> = .success(.none)
      var export: Result<ExportedFile?, any Error> = .success(nil)
      var writeTo: Result<Bool, any Error> = .success(false)
      var finished: [URL] = []
      var calls: [String] = []
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var finished: [URL] { state.withLock { $0.finished } }
    var calls: [String] { state.withLock { $0.calls } }

    func answerOptions(_ result: Result<ExportOptions, any Error>) {
      state.withLock { $0.options = result }
    }

    func answerExport(_ result: Result<ExportedFile?, any Error>) {
      state.withLock { $0.export = result }
    }

    func answerWriteTo(_ result: Result<Bool, any Error>) {
      state.withLock { $0.writeTo = result }
    }

    func options(_ attachmentId: String) async throws -> ExportOptions {
      try state.withLock { state in
        state.calls.append("options \(attachmentId)")
        return state.options
      }.get()
    }

    func export(_ attachmentId: String, action: ExportAction) async throws -> ExportedFile? {
      try state.withLock { state in
        state.calls.append("export \(attachmentId) \(action.rawValue)")
        return state.export
      }.get()
    }

    func writeTo(_ attachmentId: String, document: URL) async throws -> Bool {
      try state.withLock { state in
        state.calls.append("writeTo \(attachmentId) \(document.absoluteString)")
        return state.writeTo
      }.get()
    }

    func finished(_ url: URL) {
      state.withLock { $0.finished.append(url) }
    }
  }

  private let exporter = FakeExporter()
  private var repository: AttachmentExportRepositoryImpl {
    AttachmentExportRepositoryImpl(exporting: exporter)
  }

  @Test("should hand off the exporter's copy as the domain model")
  func handsOff() async throws {
    exporter.answerExport(
      .success(ExportedFile(url: Self.url, claimedType: Self.pdf, displayName: "report.pdf")))

    let result = try await repository.deliver(attachmentId: Self.item, action: .openWith)

    #expect(
      result
        == .handedOff(
          ticket: ExportHandoff(
            action: .openWith, contentUri: Self.url.absoluteString, mediaType: Self.pdf,
            displayName: "report.pdf")))
    #expect(exporter.calls == ["export item-1 OPEN_WITH"])
  }

  @Test("should refuse what the exporter does not offer")
  func refusesNotOffered() async throws {
    exporter.answerExport(.success(nil))
    exporter.answerWriteTo(.success(false))

    #expect(
      try await repository.deliver(attachmentId: Self.item, action: .share)
        == .refused(reason: .notOffered))
    #expect(
      try await repository.save(attachmentId: Self.item, documentUri: Self.document.absoluteString)
        == .refused(reason: .notOffered))
  }

  @Test("should refuse by why the content did not open")
  func refusesByReason() async throws {
    let reasons: [(AttachmentViewError.Reason, ExportRefusal)] = [
      (.sessionClosed, .locked),
      (.missing, .notAvailable),
      (.notAvailable, .notAvailable),
      (.corrupt, .failed),
    ]
    for (reason, refusal) in reasons {
      exporter.answerExport(.failure(AttachmentViewError(reason)))
      exporter.answerWriteTo(.failure(AttachmentViewError(reason)))

      #expect(
        try await repository.deliver(attachmentId: Self.item, action: .openWith)
          == .refused(reason: refusal), "\(reason)")
      #expect(
        try await repository.save(
          attachmentId: Self.item, documentUri: Self.document.absoluteString)
          == .refused(reason: refusal), "\(reason)")
    }
  }

  @Test("should refuse a copy or a document that could not be written")
  func refusesUnwritten() async throws {
    exporter.answerExport(.failure(CocoaError(.fileWriteOutOfSpace)))
    exporter.answerWriteTo(.failure(DocumentUnavailableError()))

    #expect(
      try await repository.deliver(attachmentId: Self.item, action: .openWith)
        == .refused(reason: .failed))
    #expect(
      try await repository.save(attachmentId: Self.item, documentUri: Self.document.absoluteString)
        == .refused(reason: .failed))
  }

  @Test("should let a cancellation through")
  func cancellation() async throws {
    exporter.answerExport(.failure(CancellationError()))

    await #expect(throws: CancellationError.self) {
      try await repository.deliver(attachmentId: Self.item, action: .openWith)
    }
  }

  @Test("should save into the document named by its URI text")
  func savesByUri() async throws {
    exporter.answerWriteTo(.success(true))

    #expect(
      try await repository.save(attachmentId: Self.item, documentUri: Self.document.absoluteString)
        == .saved)
    #expect(exporter.calls == ["writeTo item-1 \(Self.document.absoluteString)"])
  }

  @Test("should offer what the exporter decides, and nothing when the content does not open")
  func offers() async throws {
    let offered = ExportOptions(actions: [.save, .share], warning: .none)
    exporter.answerOptions(.success(offered))

    #expect(try await repository.options(attachmentId: Self.item) == offered)

    exporter.answerOptions(.failure(AttachmentViewError(.sessionClosed)))

    #expect(try await repository.options(attachmentId: Self.item) == .none)
  }

  @Test("should end the hand-off by its URI")
  func endsHandOff() async throws {
    try await repository.finished(
      ticket: ExportHandoff(
        action: .share, contentUri: Self.url.absoluteString, mediaType: Self.pdf,
        displayName: "report.pdf"))

    #expect(exporter.finished == [Self.url])
  }
}
