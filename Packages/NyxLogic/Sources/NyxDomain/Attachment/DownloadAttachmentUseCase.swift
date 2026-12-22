import NyxFoundation

/// The parameters of `DownloadAttachmentUseCase`.
public struct DownloadAttachmentParams: Sendable, Hashable {
  /// The local id of the item the user tapped, never its blob id.
  public var attachmentId: String

  public init(attachmentId: String) {
    self.attachmentId = attachmentId
  }
}

/// Downloads a received item the user tapped (`docs/protocols/attachments.md`, "On the device"
/// "Transfers the user started"): nyx-android's `DownloadAttachmentUseCase`. The item goes to the
/// transfer layer's download job, which goes on when the user leaves the app, until the lock.
/// Called while the app is visible.
///
/// A tap is how an item the automatic downloads leave alone arrives: a video or a file, an
/// image in a whistle thread, an item past its sender's daily cap. A tap on an item already
/// downloading hands it to the job as well, so it goes on in the background.
///
/// A download needs the mediator for its grant: with no authenticated socket it throws
/// `RequireConnectionUseCase.needsConnection` before anything is handed over, so the tile does not
/// spin on a transfer that cannot start. What is on the phone opens without this use case.
///
/// A download the transfer layer took also asks for the notification permission's first-transfer
/// request (`docs/protocols/push.md`, "Registration"), as a send does; it never stops the download.
public struct DownloadAttachmentUseCase: UseCase {
  private let transfers: any AttachmentTransferRepository
  private let requestNotificationPermission: RequestNotificationPermissionUseCase
  private let requireConnection: RequireConnectionUseCase
  private let log: NyxLog

  public init(
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    requireConnection: RequireConnectionUseCase
  ) {
    self.init(
      transfers: transfers, requestNotificationPermission: requestNotificationPermission,
      requireConnection: requireConnection, log: NyxLog(.attachments))
  }

  init(
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    requireConnection: RequireConnectionUseCase,
    log: NyxLog
  ) {
    self.transfers = transfers
    self.requestNotificationPermission = requestNotificationPermission
    self.requireConnection = requireConnection
    self.log = log
  }

  /// - Returns: whether the item was handed over; false, with nothing changed, when it is not one
  ///   that can be downloaded: already `AVAILABLE`, `EXPIRED`, `CORRUPT` or `REFUSED`, not a
  ///   received item, or gone.
  /// - Throws: `RequireConnectionUseCase.needsConnection` when there is no connection to the
  ///   mediator.
  public func callAsFunction(_ params: DownloadAttachmentParams) async throws -> Bool {
    if try await !requireConnection() { throw RequireConnectionUseCase.needsConnection }
    if try await !transfers.download(attachmentId: params.attachmentId) { return false }
    try await requestFirstTransferPermission(requestNotificationPermission, log: log)
    return true
  }
}

/// The shared flow's first-transfer request, after a send or a download the transfer layer took;
/// it never stops the transfer (`docs/protocols/attachments.md`, "On the device"). A failure is
/// logged by its type.
///
/// - Throws: `CancellationError` only.
func requestFirstTransferPermission(
  _ requestNotificationPermission: RequestNotificationPermissionUseCase, log: NyxLog
) async throws {
  do {
    _ = try await requestNotificationPermission(.init(trigger: .firstTransfer))
  } catch let cancellation as CancellationError {
    throw cancellation
  } catch {
    // The type only: the message of a failure can carry identifiers.
    log.warning("Notification permission not requested: \(errorTypeName(error))")
  }
}
