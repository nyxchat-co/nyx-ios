import Foundation
import NyxFoundation
import NyxProtocol

/// An error to show the user as the app-wide banner, with an optional action: nyx-android's
/// `ui/error/ErrorHandler.kt` `ErrorEvent`.
public struct ErrorEvent: Sendable {
  public let error: AppError
  /// The label of the banner's action button, if it has one.
  public let actionLabel: String?
  /// What the banner's action button does.
  public let action: (@MainActor @Sendable () -> Void)?

  public init(
    error: AppError,
    actionLabel: String? = nil,
    action: (@MainActor @Sendable () -> Void)? = nil
  ) {
    self.error = error
    self.actionLabel = actionLabel
    self.action = action
  }
}

/// The app-wide error handler the view models send their banner errors to: Android's
/// `ErrorHandler`. The banner host reads `errorEvents`.
public protocol ErrorHandler: Sendable {
  /// The errors to show, in the order they were handled.
  var errorEvents: AsyncStream<ErrorEvent> { get }

  /// Queues `error` for the banner, with an action when `actionLabel` and `action` are given.
  func handleError(
    _ error: AppError,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  )

  /// Queues `error`, turned into an `AppError` by `toAppError()`, for the banner.
  func handleError(
    _ error: any Error,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  )
}

extension ErrorHandler {
  /// Queues `error` for the banner, with no action.
  public func handleError(_ error: AppError) {
    handleError(error, actionLabel: nil, action: nil)
  }

  /// Queues `error`, turned into an `AppError`, for the banner, with no action.
  public func handleError(_ error: any Error) {
    handleError(error, actionLabel: nil, action: nil)
  }
}

/// The app's `ErrorHandler`: Android's `ErrorHandlerImpl`, a buffered channel read as a flow.
///
/// Each event goes to one reader of `errorEvents`, as a channel's `receiveAsFlow()` hands each
/// element to one collector. Up to 64 events wait for a reader, Kotlin's `Channel.BUFFERED`; an
/// event handled while 64 wait is dropped, as `trySend` fails on a full channel.
public final class ErrorHandlerImpl: ErrorHandler {
  /// Kotlin's `Channel.BUFFERED` capacity.
  static let capacity = 64

  public let errorEvents: AsyncStream<ErrorEvent>
  private let continuation: AsyncStream<ErrorEvent>.Continuation

  public init() {
    (errorEvents, continuation) = AsyncStream.makeStream(
      of: ErrorEvent.self, bufferingPolicy: .bufferingOldest(Self.capacity))
  }

  public func handleError(
    _ error: AppError,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  ) {
    continuation.yield(ErrorEvent(error: error, actionLabel: actionLabel, action: action))
  }

  public func handleError(
    _ error: any Error,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  ) {
    handleError(error.toAppError(), actionLabel: actionLabel, action: action)
  }
}

extension Error {
  /// This error as an `AppError`.
  ///
  /// - An `AppError` is itself, so the banner names the real problem.
  /// - A failure to reach the network (no connection, an unknown host, a refused connection or a
  ///   timeout: Java's `UnknownHostException`, `ConnectException` and `SocketTimeoutException`) is
  ///   a network error.
  /// - A frame refused for its size (`FrameTooLargeError`) is a validation error that says the
  ///   message is too long; the connection is fine, the message is not.
  /// - Anything else is an unknown error with the error's message, and the error as its cause, but
  ///   for a `NameOnlyError`, which is named and not attached.
  ///
  /// Android's `SecurityException`, `IllegalArgumentException` and `SQLiteException` cases have no
  /// Swift error type to match; the data layer reports those failures as `AppError`s already.
  public func toAppError() -> AppError {
    if let appError = self as? AppError { return appError }
    if let urlError = self as? URLError, Self.networkFailures.contains(urlError.code) {
      return .networkError(
        message: "Network connection error. Please check your internet connection.",
        cause: self
      )
    }
    if self is FrameTooLargeError {
      return .validationError(
        message: "Message is too long", messageKey: "error_message_too_long", cause: self)
    }
    // A `NameOnlyError` (Navia's) is not the cause: its values can quote DIDs, and its name is
    // already the message.
    return .unknownError(
      message: throwableMessage(self) ?? "An unexpected error occurred",
      cause: self is any NameOnlyError ? nil : self)
  }

  /// The `URLError` codes of a network that could not be reached.
  private static var networkFailures: Set<URLError.Code> {
    [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut]
  }
}
