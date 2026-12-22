import NyxL10n

/// What the transfer jobs show (`docs/protocols/attachments.md`, "On the device").
///
/// iOS shows a transfer the user started as a continued processing task
/// (`BGContinuedProcessingTask`, iOS 26 and later), with the system's own progress and the title
/// given here; a transfer that runs in background task time shows nothing. Each title is one of
/// three fixed texts, in the language the user picked (`L10n`), with a progress that is a share
/// in units of no size (`TransferProgress`): never a filename, a media kind, a size, a thumbnail
/// or a conversation. Building one opens no key.
public struct TransferNotifications: Sendable {
  private let text: @Sendable (L10nKey) -> String

  /// The titles in the app's language.
  public init() {
    self.init(text: { L10n.string($0) })
  }

  /// The titles `text` gives each key, for tests.
  init(text: @escaping @Sendable (L10nKey) -> String) {
    self.text = text
  }

  /// `PrepareService`, and the worker while it prepares: "Preparing attachment".
  public func preparing() -> String { text(.notificationTransferPreparing) }

  /// The upload task and the worker uploading: "Sending attachment".
  public func sending() -> String { text(.notificationTransferSending) }

  /// The download task and the worker downloading: "Downloading attachment".
  public func downloading() -> String { text(.notificationTransferDownloading) }

  /// The title of `phase`.
  public func of(_ phase: TransferPhase) -> String {
    switch phase {
    case .prepare: preparing()
    case .upload: sending()
    case .download: downloading()
    }
  }
}
