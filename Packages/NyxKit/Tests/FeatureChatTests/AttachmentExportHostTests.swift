import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

/// The screen's half of an export (`docs/protocols/attachments.md`, "On the device"), over a
/// launcher that records what is launched and does what the attachment layer's share sheet and
/// document picker do: a ready hand-off is launched once with its `ExportHandoff` and its copy goes
/// once its share sheet is gone, or when nothing takes it, a save is launched for the document the
/// bytes name and says it is saved once the user picked where it went, a copy or a save shows as
/// preparing, and nothing is launched once the screen is no longer active. nyx-android's
/// `AttachmentExportHostTest`, case for case but the last.
///
/// Android composes the host over an `ActivityResultRegistry` that records each launch; here the
/// host's `AttachmentExportHostDriver` runs over a `RecordingExportLauncher`, and `settle()` is
/// what a recomposition does: the jobs run, then what the export asks to start is started.
/// Android's other app returning is the share sheet going, which the launcher reports by
/// returning. "Preparing…" on screen is `AttachmentExportUi.preparing`, which the host draws as
/// `ExportPreparingIndicator`. `the document picker is asked for the save's type and suggested
/// name, and returns only a created document` checks Android's `SaveDocumentContract`, whose iOS
/// counterpart is the composition root's launcher (`docs/parity.md`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AttachmentExportHostTests {
  private static let item = "item-1"
  private static let pdf = "application/pdf"
  private static let zip = "application/zip"

  private static let fileItem = AttachmentUi(
    id: item,
    messageId: "message-1",
    kind: .file,
    claimedKind: .file,
    mediaType: pdf,
    sniffedType: pdf,
    shownMediaType: pdf,
    typeMismatch: false,
    aspectRatio: nil,
    durationMs: nil,
    size: 184_000,
    name: "report.pdf",
    waveform: nil,
    state: .available,
    progress: nil,
    isOwn: false,
    previewRef: nil,
    contentRef: nil,
    actions: [.export],
    status: nil)

  private let exports = FakeAttachmentExportRepository()
  private let scope = BaseViewModel(logCategory: .attachments)
  private lazy var launcher = RecordingExportLauncher(exports: exports)
  private var messages: [L10nKey] = []
  private lazy var export = AttachmentExportController(
    scope: scope,
    exportAttachment: ExportAttachmentUseCase(exports: exports),
    onMessage: { [unowned self] in messages.append($0) })
  private lazy var host = AttachmentExportHostDriver(export: export, launcher: launcher)

  init() {
    // The screen is on and active, as the composed host is resumed
    host.onScreenActive(true)
  }

  // MARK: The hand-off

  @Test("should launch a ready hand-off once, and its copy goes once the share sheet is gone")
  func launchesOnceThenDeletes() async {
    let ticket = ticket(.share)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    let sheet = TestGate()
    launcher.sheet = sheet

    await choose(.share, settles: false)
    #expect(await advanceUntilIdle(scope))
    host.launchPending()

    // Then launched once with the hand-off, and waiting for it while its sheet is up
    #expect(await waitUntil { self.launcher.launched.count == 1 })
    host.launchPending()
    #expect(launcher.launched == [.ticket(ticket)])
    #expect(export.state.launch == nil)
    #expect(export.state.awaiting == .ticket(ticket))
    #expect(!exports.calls.contains(.finished(ticket: ticket)))

    // When the share sheet goes, whatever the user did there
    sheet.open()
    await settle()

    // Then the copy goes, ended once, by the launcher
    #expect(exports.calls.filter { $0 == .finished(ticket: ticket) }.count == 1)
    #expect(export.state == AttachmentExportUi())
    #expect(launcher.launched.count == 1)
  }

  @Test("should delete the copy and say so when no app takes the hand-off")
  func noAppTakesHandOff() async {
    let ticket = ticket(.openWith)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    launcher.failure = TestFailure("no share sheet")

    await choose(.openWith)
    await settle()

    #expect(launcher.launched.isEmpty)
    #expect(exports.calls.filter { $0 == .finished(ticket: ticket) }.count == 1)
    #expect(messages == [.attachmentExportNoApp])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should show the copy as preparing until it is ready")
  func preparingUntilReady() async {
    let ticket = ticket(.share)
    let copied = TestGate()
    exports.stub {
      $0.deliver = { _, _ in
        try await copied.wait()
        return .handedOff(ticket: ticket)
      }
    }

    await choose(.share, settles: false)
    #expect(
      await waitUntil {
        self.exports.calls.contains(.deliver(attachmentId: Self.item, action: .share))
      })
    #expect(export.state.preparing)
    #expect(L10n.string(.attachmentExportPreparing) == "Preparing…")
    #expect(launcher.launched.isEmpty)

    copied.open()
    await settle()

    #expect(!export.state.preparing)
    #expect(launcher.launched == [.ticket(ticket)])
  }

  @Test("should launch nothing for a copy that is ready after the screen was left, and delete it")
  func nothingAfterLeaving() async {
    let ticket = ticket(.share)
    let copied = TestGate()
    exports.stub {
      $0.deliver = { _, _ in
        try await copied.wait()
        return .handedOff(ticket: ticket)
      }
    }

    await choose(.share, settles: false)
    #expect(
      await waitUntil {
        self.exports.calls.contains(.deliver(attachmentId: Self.item, action: .share))
      })

    // When another screen comes over this one, then the copy is ready
    host.onScreenActive(false)
    copied.open()
    await settle()

    // When the user comes back
    host.onScreenActive(true)
    await settle()

    // Then nothing comes up unasked, and the copy is gone
    #expect(launcher.launched.isEmpty)
    #expect(exports.calls.contains(.finished(ticket: ticket)))
    #expect(export.state == AttachmentExportUi())
  }

  // MARK: The save

  @Test(
    "should launch a save as the document the bytes name, and say it is saved once the user picked where it went"
  )
  func savesIntoReturnedDocument() async {
    exports.stub { $0.save = { _, _ in .saved } }
    let request = ExportSaveRequest(
      attachmentId: Self.item, mediaType: Self.zip, fileName: "report.zip")

    await choose(.save)

    // The save is launched as what the bytes are, not as the item's name and claimed type, and
    // its item written once, by the launcher
    #expect(launcher.launched == [.save(request)])
    #expect(
      exports.calls.filter { if case .save = $0 { true } else { false } }
        == [
          .save(
            attachmentId: Self.item, documentUri: RecordingExportLauncher.document(for: request))
        ])
    #expect(messages == [.attachmentExportSaved])
    #expect(export.state == AttachmentExportUi())
  }

  // MARK: Fixtures

  /// Raises the menu of the file and picks `action` from it, as the user would. A save of it
  /// creates "report.zip", as the data layer names "report.pdf" whose bytes are a ZIP.
  private func choose(_ action: ExportAction, settles: Bool = true) async {
    let save =
      action == .save ? SaveDocument(fileName: "report.zip", mediaType: Self.zip) : nil
    exports.stub {
      $0.options = { _ in ExportOptions(actions: [action], warning: .none, save: save) }
    }
    export.open(Self.fileItem)
    await settle()
    export.choose(action)
    if settles { await settle() }
  }

  /// What a recomposition does: the export's jobs run, then the host starts what it asks to.
  private func settle() async {
    #expect(await advanceUntilIdle(scope))
    host.launchPending()
    #expect(await advanceUntilIdle(scope))
  }

  private func ticket(_ action: ExportAction) -> ExportHandoff {
    ExportHandoff(
      action: action, contentUri: "content://com.nyx.nyxchat.export/abc", mediaType: Self.pdf,
      displayName: "report.pdf")
  }
}

/// An `AttachmentExportLauncher` that does over `exports` what the composition root's does through
/// the attachment layer's `ShareSheetExport` and `DocumentPickerExport`, with no share sheet or
/// document picker shown, and records each launch. A hand-off is ended through `exports` once its
/// sheet is gone; a save writes its item through `exports` into a document of its own
/// (`document(for:)`) before its picker shows, and answers what the save refused, or the user's
/// pick. The sheet and the picker are gone at once, unless `sheet` holds them up until it opens;
/// the user picks where a save goes while `picks` is true, and cancels the picker otherwise. While
/// `failure` is set, a launch throws it before anything shows.
@MainActor
final class RecordingExportLauncher: AttachmentExportLauncher {
  private let exports: FakeAttachmentExportRepository
  private(set) var launched: [ExportLaunch] = []
  var failure: (any Error)?
  var sheet: TestGate?
  var picks = true

  init(exports: FakeAttachmentExportRepository) {
    self.exports = exports
  }

  /// The document a save of `request` writes its item into before its picker shows.
  static func document(for request: ExportSaveRequest) -> String {
    "file:///tmp/exports/\(request.fileName)"
  }

  func deliver(_ ticket: ExportHandoff) async throws {
    if let failure { throw failure }
    launched.append(.ticket(ticket))
    try await sheet?.wait()
    try await exports.finished(ticket: ticket)
  }

  func save(_ request: ExportSaveRequest) async throws -> ExportAttachmentResult? {
    if let failure { throw failure }
    launched.append(.save(request))
    let result = try await exports.save(
      attachmentId: request.attachmentId, documentUri: Self.document(for: request))
    guard result == .saved else { return result }
    try await sheet?.wait()
    return picks ? .saved : nil
  }
}
