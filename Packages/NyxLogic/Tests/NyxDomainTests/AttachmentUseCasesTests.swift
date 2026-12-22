import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// Stopping a download from the ring on its bubble (`docs/protocols/attachments.md`, "On the
/// device") hands the item to the transfer layer and reports whether a download was there to stop.
/// nyx-android's `CancelAttachmentDownloadUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct CancelAttachmentDownloadUseCaseTests {
  private let transfers = FakeAttachmentTransferRepository()

  private var useCase: CancelAttachmentDownloadUseCase {
    CancelAttachmentDownloadUseCase(transfers: transfers)
  }

  @Test("should stop the download through the transfer layer while the item is downloading")
  func stops() async throws {
    transfers.stub { $0.stopDownload = { $0 == "item-1" } }

    #expect(try await useCase("item-1"))
    #expect(transfers.calls == [.stopDownload(attachmentId: "item-1")])
  }

  @Test("should report nothing stopped when the item is not downloading")
  func nothingToStop() async throws {
    transfers.stub { $0.stopDownload = { _ in false } }

    #expect(try await !useCase("item-1"))
  }

  @Test("should touch nothing for a blank id")
  func blankId() async throws {
    #expect(try await !useCase("  "))
    #expect(transfers.calls.isEmpty)
  }
}

/// Cancelling an attachment message from its bubble (`docs/protocols/attachments.md`, "On the
/// device") hands the message to the transfer layer and reports whether anything was there to
/// cancel. nyx-android's `CancelAttachmentSendUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct CancelAttachmentSendUseCaseTests {
  private let transfers = FakeAttachmentTransferRepository()

  private var useCase: CancelAttachmentSendUseCase {
    CancelAttachmentSendUseCase(transfers: transfers)
  }

  @Test("should cancel through the transfer layer when the message is still being sent")
  func cancels() async throws {
    transfers.stub { $0.cancel = { $0 == "message-1" } }

    #expect(try await useCase("message-1"))
    #expect(transfers.calls == [.cancel(messageId: "message-1")])
  }

  @Test("should report nothing cancelled when the message already left")
  func alreadyLeft() async throws {
    transfers.stub { $0.cancel = { _ in false } }

    #expect(try await !useCase("message-1"))
  }

  @Test("should touch nothing for a blank id")
  func blankId() async throws {
    #expect(try await !useCase("  "))
    #expect(transfers.calls.isEmpty)
  }
}

/// `DownloadAttachmentUseCase` (`docs/protocols/attachments.md`, "On the device"): a tap
/// hands the item to the transfer layer, whose download job runs under "Downloading attachment",
/// and asks for the shared flow's first-transfer notification permission; an item that cannot be
/// downloaded asks for nothing. nyx-android's `DownloadAttachmentUseCaseTest`, with the real
/// permission use case over its fakes in place of a mock of it.
@Suite(.timeLimit(.minutes(1)))
struct DownloadAttachmentUseCaseTests {
  private static let itemId = "item-1"

  private let transfers = FakeAttachmentTransferRepository()
  private let access = FakeNotificationAccessRepository()
  private let setting = FakePushAllowance()
  private let prompter = RecordingNotificationPermissionPrompter()
  private let socket = FakeWebSocketRepository(connected: true)
  private let logSink = RecordingLogSink()

  private var useCase: DownloadAttachmentUseCase {
    DownloadAttachmentUseCase(
      transfers: transfers,
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access, pushAllowed: setting.read, prompter: prompter),
      requireConnection: RequireConnectionUseCase(webSocketRepository: socket),
      log: logSink.log(.attachments))
  }

  @Test("should hand the tapped item to the transfers, then ask for the first-transfer permission")
  func handsOverThenAsks() async throws {
    // Given - at a level without push, which only the PIN trigger stops at
    let timeline = Timeline()
    transfers.stub { stubs in
      stubs.download = { _ in
        timeline.record("download")
        return true
      }
    }
    access.stub { stubs in
      stubs.wasPermissionRequested = {
        timeline.record("permission")
        return false
      }
    }
    setting.allowed = false

    // When
    let handed = try await useCase(DownloadAttachmentParams(attachmentId: Self.itemId))

    // Then
    #expect(handed)
    #expect(transfers.calls == [.download(attachmentId: Self.itemId)])
    #expect(timeline.events == ["download", "permission"])
    #expect(prompter.requests == 1)
  }

  @Test("should say it needs a connection, and hand nothing over, when the socket is down")
  func needsConnection() async {
    // Given - a socket that does not authenticate within the grace
    socket.stub { $0.awaitConnected = { _ in false } }

    // When / Then - the tap fails fast with the banner's message
    await #expect(throws: AppError.self) {
      try await useCase(DownloadAttachmentParams(attachmentId: Self.itemId))
    }
    #expect(transfers.calls.isEmpty)
    #expect(access.calls.isEmpty)
    #expect(
      socket.calls == [
        .awaitConnected(
          timeoutMs: AppConstants.WebSocket.networkActionGrace.wholeMilliseconds)
      ])
  }

  @Test("should ask for nothing when the item cannot be downloaded")
  func cannotBeDownloaded() async throws {
    // Given - already AVAILABLE, EXPIRED, CORRUPT or REFUSED, or gone
    transfers.stub { $0.download = { _ in false } }

    // When
    let handed = try await useCase(DownloadAttachmentParams(attachmentId: Self.itemId))

    // Then
    #expect(!handed)
    #expect(access.calls.isEmpty)
    #expect(prompter.requests == 0)
  }

  @Test("should keep the download when the permission request fails")
  func permissionFails() async throws {
    // Given
    transfers.stub { $0.download = { _ in true } }
    access.stub { $0.wasPermissionRequested = { throw TestFailure("no window scene") } }

    // When / Then
    #expect(try await useCase(DownloadAttachmentParams(attachmentId: Self.itemId)))
    #expect(
      logSink.messages(at: .warning) == ["Notification permission not requested: TestFailure"])
  }

  // MARK: iOS additions

  @Test("should let a cancellation of the permission request through")
  func permissionCancelled() async {
    transfers.stub { $0.download = { _ in true } }
    access.stub { $0.wasPermissionRequested = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      try await useCase(DownloadAttachmentParams(attachmentId: Self.itemId))
    }
  }
}

/// `ExportAttachmentUseCase` (`docs/protocols/attachments.md`, "On the device"): each request goes
/// to the export repository as the domain model, and a hand-off asked for "Save to device" is
/// refused before anything is decrypted. nyx-android's `ExportAttachmentUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ExportAttachmentUseCaseTests {
  private static let itemId = "item-1"
  private static let document = "content://com.android.providers.downloads.documents/document/42"

  private let exports = FakeAttachmentExportRepository()

  private var useCase: ExportAttachmentUseCase { ExportAttachmentUseCase(exports: exports) }

  @Test("should answer what the item offers")
  func options() async throws {
    let options = ExportOptions(actions: [.save, .openWith, .share], warning: .otherApp)
    exports.stub { $0.options = { _ in options } }

    #expect(try await useCase(.options(attachmentId: Self.itemId)) == .offered(options: options))
  }

  @Test("should hand an item off for open with and share")
  func deliver() async throws {
    for action in [ExportAction.openWith, .share] {
      let handedOff = ExportAttachmentResult.handedOff(ticket: ticket(action))
      exports.stub { $0.deliver = { _, _ in handedOff } }

      #expect(
        try await useCase(.deliver(attachmentId: Self.itemId, action: action)) == handedOff,
        "\(action)")
    }
    #expect(
      exports.calls == [
        .deliver(attachmentId: Self.itemId, action: .openWith),
        .deliver(attachmentId: Self.itemId, action: .share),
      ])
  }

  @Test("should refuse a hand-off for save before the repository decrypts anything")
  func handOffForSave() async throws {
    let result = try await useCase(.deliver(attachmentId: Self.itemId, action: .save))

    #expect(result == .refused(reason: .notOffered))
    #expect(exports.calls.isEmpty)
  }

  @Test("should save into the user's document and pass the repository's refusal on")
  func save() async throws {
    exports.stub { $0.save = { _, _ in .saved } }
    #expect(
      try await useCase(.save(attachmentId: Self.itemId, documentUri: Self.document)) == .saved)

    exports.stub { $0.save = { _, _ in .refused(reason: .locked) } }
    #expect(
      try await useCase(.save(attachmentId: Self.itemId, documentUri: Self.document))
        == .refused(reason: .locked))
    #expect(
      exports.calls
        == Array(
          repeating: .save(attachmentId: Self.itemId, documentUri: Self.document), count: 2))
  }

  @Test("should end the hand-off when the other app returns")
  func finished() async throws {
    let ticket = ticket(.openWith)

    let result = try await useCase(.finished(ticket: ticket))

    #expect(result == .finished)
    #expect(exports.calls == [.finished(ticket: ticket)])
  }

  @Test("should keep the URI, the type and the name out of the models' strings")
  func modelsKeepSecretsOut() {
    let models: [any CustomStringConvertible & CustomDebugStringConvertible] = [
      ticket(.share),
      ExportAttachmentRequest.save(attachmentId: Self.itemId, documentUri: Self.document),
      ExportAttachmentRequest.finished(ticket: ticket(.share)),
    ]
    let text = models.map { "\($0.description) \($0.debugDescription)" }.joined(separator: ", ")

    for secret in ["content://", "report.pdf", "application/pdf", Self.document] {
      #expect(!text.contains(secret), "\(secret)")
    }
  }

  private func ticket(_ action: ExportAction) -> ExportHandoff {
    ExportHandoff(
      action: action, contentUri: "content://com.nyx.nyxchat.export/export/a.pdf",
      mediaType: "application/pdf", displayName: "report.pdf")
  }
}

/// The reasons attachment messages failed (`docs/protocols/attachments.md`) reach a chat as the
/// transfer layer records them, with nothing added or dropped on the way. nyx-android's
/// `ObserveAttachmentSendFailuresUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ObserveAttachmentSendFailuresUseCaseTests {
  @Test("should hand out the transfer layer's failures as they stand")
  func asTheyStand() async {
    let transfers = FakeAttachmentTransferRepository()
    let failures = OSAllocatedUnfairLock<[String: AttachmentSendFailure]>(
      initialState: ["message-1": .dailyLimit])
    transfers.stub { stubs in
      stubs.sendFailures = {
        let current = failures.withLock { $0 }
        return AsyncStream { continuation in
          continuation.yield(current)
          continuation.finish()
        }
      }
    }
    let useCase = ObserveAttachmentSendFailuresUseCase(transfers: transfers)

    #expect(await first(useCase()) == ["message-1": .dailyLimit])
    failures.withLock { $0 = [:] }
    #expect(await first(useCase()) == [:])
  }

  private func first(
    _ stream: AsyncStream<[String: AttachmentSendFailure]>
  ) async -> [String: AttachmentSendFailure]? {
    for await value in stream { return value }
    return nil
  }
}
