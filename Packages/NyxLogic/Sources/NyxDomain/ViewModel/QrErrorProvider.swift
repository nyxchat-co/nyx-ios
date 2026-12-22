/// Where the QR code screen sends the banner for a failed generation, for the app-wide banner:
/// nyx-android's `ui/error/QrErrorProvider.kt`. The banner host reads `qrErrors` and shows each
/// message, which is a `BannerMessage`, so the banner holds localized copy and never a failure's
/// text.
public protocol QrErrorProvider: Sendable {
  /// The messages to show, in the order they were sent.
  var qrErrors: AsyncStream<BannerMessage> { get }

  /// Queues `message` for the banner.
  func showQrError(_ message: BannerMessage)
}

/// The app's `QrErrorProvider`: Android's `QrErrorProviderImpl`, a buffered channel read as a
/// flow, as `ErrorHandlerImpl` is.
///
/// Each message goes to one reader of `qrErrors`, as a channel's `receiveAsFlow()` hands each
/// element to one collector. Up to 64 messages wait for a reader, Kotlin's `Channel.BUFFERED`; a
/// message sent while 64 wait is dropped, as `trySend` fails on a full channel.
public final class QrErrorProviderImpl: QrErrorProvider {
  /// Kotlin's `Channel.BUFFERED` capacity.
  static let capacity = 64

  public let qrErrors: AsyncStream<BannerMessage>
  private let continuation: AsyncStream<BannerMessage>.Continuation

  public init() {
    (qrErrors, continuation) = AsyncStream.makeStream(
      of: BannerMessage.self, bufferingPolicy: .bufferingOldest(Self.capacity))
  }

  public func showQrError(_ message: BannerMessage) {
    continuation.yield(message)
  }
}
