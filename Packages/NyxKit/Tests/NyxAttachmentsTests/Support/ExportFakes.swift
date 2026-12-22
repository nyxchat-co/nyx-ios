import Foundation
import NyxDomain
import UIKit
import os

@testable import NyxAttachments

/// An export repository that records the hand-offs ended and the saves asked for, and answers a
/// save with `saveResult` after writing `saveBytes` into its document.
final class FakeExportRepository: AttachmentExportRepository, Sendable {
  private struct State {
    var finished: [ExportHandoff] = []
    var saves: [(attachmentId: String, documentUri: String)] = []
    var saveResult: ExportAttachmentResult = .saved
    var saveBytes = Data("saved".utf8)
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  var finishedHandoffs: [ExportHandoff] { state.withLockUnchecked { $0.finished } }
  var saves: [(attachmentId: String, documentUri: String)] { state.withLockUnchecked { $0.saves } }

  func answerSave(_ result: ExportAttachmentResult) {
    state.withLockUnchecked { $0.saveResult = result }
  }

  func options(attachmentId: String) async throws -> ExportOptions { .none }

  func deliver(attachmentId: String, action: ExportAction) async throws -> ExportAttachmentResult {
    .refused(reason: .notOffered)
  }

  func save(attachmentId: String, documentUri: String) async throws -> ExportAttachmentResult {
    let (result, bytes) = state.withLockUnchecked { state in
      state.saves.append((attachmentId, documentUri))
      return (state.saveResult, state.saveBytes)
    }
    if result == .saved, let url = URL(string: documentUri) { try bytes.write(to: url) }
    return result
  }

  func finished(ticket: ExportHandoff) async throws {
    state.withLockUnchecked { $0.finished.append(ticket) }
  }
}

/// A sheet presentation that records each sheet it was asked to show, the view controller it was
/// to show over, and the call that reports it gone, and shows nothing: a sheet stays up until the
/// test answers as the user or UIKit would.
@MainActor
final class FakeSheetPresentation {
  private(set) var shown:
    [(sheet: UIViewController, host: UIViewController, gone: @Sendable () -> Void)] = []

  var present: PresentSheet {
    { [self] sheet, host, gone in shown.append((sheet, host, gone)) }
  }
}
