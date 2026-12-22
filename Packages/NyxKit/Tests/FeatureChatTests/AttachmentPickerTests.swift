import Foundation
import NyxDomain
import NyxTestSupport
import PhotosUI
import Testing
import UIKit

@testable import FeatureChat

/// The attach sheet's system pickers (iOS-only; `docs/parity.md`, Platform differences, Chat
/// pickers): what each request opens, its end reported at once with whether picks are being staged,
/// and its picks staged and reported once, in pick order, after that. Without staging, the
/// document picker's copies are deleted. nyx-android launches its pickers through activity result
/// contracts, which its tests do not open.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AttachmentPickerTests {
  @Test("the photo picker picks up to ten originals in pick order, videos only where offered")
  func photoPicker() throws {
    let picking = SystemAttachmentPicking(staging: nil)
    let media: [(Bool, AttachmentPickerRequest.PhotoMedia)] = [
      (true, .imagesAndVideos), (false, .imagesOnly),
    ]

    for (offersVideo, shown) in media {
      let request = AttachmentPickerRequest.photos(offersVideo: offersVideo)
      #expect(request.photoMedia == shown)
      #expect(request.documentTypes.isEmpty)
      let built = picking.makePicker(for: request, onFinished: { _ in }, onPicked: { _ in })
      let picker = try #require(built as? PHPickerViewController)
      #expect(picker.configuration.selectionLimit == SendAttachmentsUseCase.maxItems)
      #expect(picker.configuration.selection == .ordered)
      #expect(picker.configuration.preferredAssetRepresentationMode == .current)
    }
  }

  @Test("the document picker opens any file, several at once")
  func documentPicker() throws {
    let built = SystemAttachmentPicking(staging: nil).makePicker(
      for: .documents, onFinished: { _ in }, onPicked: { _ in })
    let picker = try #require(built as? UIDocumentPickerViewController)

    #expect(AttachmentPickerRequest.documents.documentTypes == [.item])
    #expect(AttachmentPickerRequest.documents.photoMedia == nil)
    #expect(picker.allowsMultipleSelection)
  }

  @Test(
    "the picker's end is reported at once as staging, then the picks once, in pick order, once staged"
  )
  func reportsOnce() async throws {
    let staging = RecordingPickStaging()
    let reports = PickReports()
    // The picker holds its delegate weakly, so the picking that keeps it stays for the test, as
    // the screen keeps it while its sheet is up
    let picking = SystemAttachmentPicking(staging: staging)
    let built = picking.makePicker(
      for: .documents, onFinished: { reports.finished.append($0) },
      onPicked: { reports.picked.append($0) })
    let picker = try #require(built as? UIDocumentPickerViewController)
    let urls = [URL(fileURLWithPath: "/tmp/b.pdf"), URL(fileURLWithPath: "/tmp/a.pdf")]

    picker.delegate?.documentPicker?(picker, didPickDocumentsAt: urls)
    // Reported in the delegate's call, before the staging runs: the composer is busy from here
    #expect(reports.finished == [true])
    #expect(reports.picked.isEmpty)
    #expect(staging.documents.isEmpty)
    // A second end, as a cancel arriving late, reports nothing more
    picker.delegate?.documentPickerWasCancelled?(picker)

    #expect(await waitUntil { reports.picked.count == 1 })
    #expect(reports.finished == [true])
    #expect(reports.picked == [["staged:/tmp/b.pdf", "staged:/tmp/a.pdf"]])
    #expect(staging.documents == [urls])
    withExtendedLifetime(picking) {}
  }

  @Test("a cancel reports no staging and no picks, and without staging nothing is picked")
  func cancelAndNoStaging() async throws {
    let reports = PickReports()
    let staged = SystemAttachmentPicking(staging: RecordingPickStaging())
    let cancelled = try #require(
      staged.makePicker(
        for: .documents, onFinished: { reports.finished.append($0) },
        onPicked: { reports.picked.append($0) }) as? UIDocumentPickerViewController)
    cancelled.delegate?.documentPickerWasCancelled?(cancelled)
    #expect(await waitUntil { reports.picked.count == 1 })

    let unstaging = SystemAttachmentPicking(staging: nil)
    let unstaged = try #require(
      unstaging.makePicker(
        for: .documents, onFinished: { reports.finished.append($0) },
        onPicked: { reports.picked.append($0) }) as? UIDocumentPickerViewController)
    unstaged.delegate?.documentPicker?(unstaged, didPickDocumentsAt: [URL(fileURLWithPath: "/a")])
    #expect(await waitUntil { reports.picked.count == 2 })

    // The photo picker reports a cancel as no results
    let photos = try #require(
      staged.makePicker(
        for: .photos(offersVideo: true), onFinished: { reports.finished.append($0) },
        onPicked: { reports.picked.append($0) }) as? PHPickerViewController)
    photos.delegate?.picker(photos, didFinishPicking: [])
    #expect(await waitUntil { reports.picked.count == 3 })

    #expect(reports.finished == [false, false, false])
    #expect(reports.picked == [[], [], []])
    withExtendedLifetime((staged, unstaging)) {}
  }

  @Test("without staging the document picker's copies are deleted, as nothing will read them")
  func unstagedCopiesDeleted() async throws {
    let inbox = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AttachmentPickerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: inbox) }
    let copies = ["minutes.docx", "notes.pdf"].map { inbox.appendingPathComponent($0) }
    for copy in copies { try Data("plaintext".utf8).write(to: copy) }
    let reports = PickReports()
    let picking = SystemAttachmentPicking(staging: nil)
    let picker = try #require(
      picking.makePicker(
        for: .documents, onFinished: { reports.finished.append($0) },
        onPicked: { reports.picked.append($0) }) as? UIDocumentPickerViewController)

    picker.delegate?.documentPicker?(picker, didPickDocumentsAt: copies)
    #expect(await waitUntil { reports.picked.count == 1 })

    #expect(reports.finished == [false])
    #expect(reports.picked == [[]])
    for copy in copies { #expect(!FileManager.default.fileExists(atPath: copy.path)) }
    withExtendedLifetime(picking) {}
  }
}

/// What a picker reported, in order: whether each end was staging, and each set of picks.
@MainActor
private final class PickReports {
  var finished: [Bool] = []
  var picked: [[String]] = []
}
